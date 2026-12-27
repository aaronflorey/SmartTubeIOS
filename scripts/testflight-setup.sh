#!/usr/bin/env bash
# Sets up TestFlight for one iOS app and stores what CI needs in Infisical.
#
#   testflight-setup.sh --bundle-id com.example.app --name "Example" [--tester EMAIL] [--check]
#
# Each step looks for its resource before creating it, so running again
# changes nothing that is already in place:
#
#   bundle ID                 App Store Connect, by identifier
#   distribution certificate  this machine's state directory, then the copy
#                             already in Infisical; reused only while the
#                             account still lists it and it has not expired
#   provisioning profile      App Store Connect, by name
#   app record                App Store Connect, by bundle ID
#   TestFlight group          App Store Connect, by name
#
# --name is the App Store name of a new app record and the name of a new
# bundle ID. --tester adds an App Store Connect user to the internal group.
# --check reports what exists and what a run would create, and changes
# nothing in App Store Connect or Infisical.
#
# Environment:
#   ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY_PATH
#       Required. A team API key with the Admin role
#       (App Store Connect > Users and Access > Integrations).
#   APPLE_ID
#       Apple Account that creates the app record when there is none: the API
#       key cannot. Prompts for the password and a two-factor code.
#   INFISICAL_ENV (prod), INFISICAL_PATH (/), INFISICAL_PROJECT_ID
#       Where the secrets go. Without a project ID, run from a directory that
#       "infisical init" has linked to the project.
#   STATE_DIR (~/.local/state/testflight-setup)
#       Keeps the signing files. Every app on the team shares the certificate.
set -euo pipefail
umask 077

die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*" >&2; }
have() { echo "    found   $*" >&2; }
want() { echo "    missing $*" >&2; missing=$((missing + 1)); }

bundle_id='' name='' tester='' check=false missing=0
while (($#)); do
  case $1 in
    --bundle-id) bundle_id=${2:-}; shift 2 || die "--bundle-id needs a value" ;;
    --name) name=${2:-}; shift 2 || die "--name needs a value" ;;
    --tester) tester=${2:-}; shift 2 || die "--tester needs a value" ;;
    --check) check=true; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument $1 (see --help)" ;;
  esac
done
[[ -n $bundle_id && -n $name ]] || die "--bundle-id and --name are required (see --help)"

for tool in asc infisical jq openssl; do
  command -v "$tool" >/dev/null || die "$tool is not installed"
done
: "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_PRIVATE_KEY_PATH:?}"
[[ -f $ASC_PRIVATE_KEY_PATH ]] || die "no private key at $ASC_PRIVATE_KEY_PATH"

state=${STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/testflight-setup}/$ASC_ISSUER_ID
mkdir -p "$state"
key=$state/distribution.key
cer=$state/distribution.cer
p12=$state/distribution.p12
password_file=$state/distribution.p12.password
profile=$state/$bundle_id.mobileprovision
today=$(date -u +%Y-%m-%d)

# Only the API key above may authenticate: no profile, token or keychain entry
# left over from another app.
unset ASC_PROFILE ASC_KEY_TYPE ASC_PRIVATE_KEY ASC_PRIVATE_KEY_B64 \
  ASC_BEARER_TOKEN ASC_BEARER_TOKEN_COMMAND ASC_APP_ID
export ASC_BYPASS_KEYCHAIN=1 ASC_CONFIG_PATH="$state/asc-config.json" ASC_TELEMETRY_DISABLED=1

infisical_args=(--env "${INFISICAL_ENV:-prod}" --path "${INFISICAL_PATH:-/}")
[[ -z ${INFISICAL_PROJECT_ID:-} ]] || infisical_args+=(--projectId "$INFISICAL_PROJECT_ID")
# Prints nothing when the secret does not exist.
stored() { infisical secrets get "$1" --plain "${infisical_args[@]}"; }

# Before anything is created, so a missing Infisical login stops the run here.
stored_p12=$(stored IOS_DISTRIBUTION_P12_B64) ||
  die "cannot read Infisical: run 'infisical login', and 'infisical init' in this directory or set INFISICAL_PROJECT_ID"

log "Bundle ID"
bundle=$(asc bundle-ids list --identifier "$bundle_id" --paginate --output json |
  jq -r --arg id "$bundle_id" 'first(.data[] | select(.attributes.identifier == $id) | .id) // empty')
if [[ -n $bundle ]]; then
  have "$bundle_id"
elif $check; then
  want "$bundle_id"
else
  bundle=$(asc bundle-ids create --identifier "$bundle_id" --name "$name" --platform IOS --output json |
    jq -r .data.id)
  log "Registered $bundle_id"
fi

log "Distribution certificate"
if [[ ! -s $p12 && ! -s $key && -n $stored_p12 ]]; then
  openssl base64 -d -A <<<"$stored_p12" >"$p12"
  printf '%s' "$(stored IOS_DISTRIBUTION_P12_PASSWORD)" >"$password_file"
  openssl pkcs12 -in "$p12" -passin "file:$password_file" -nokeys -clcerts |
    openssl x509 -outform der -out "$cer" ||
    die "the certificate stored in Infisical does not open with its stored password"
fi
unset stored_p12
certificate_id=''
if [[ -s $cer ]]; then
  certificate_id=$(asc certificates list --certificate-type DISTRIBUTION --paginate --output json |
    jq -r --arg content "$(openssl base64 -A -in "$cer")" --arg today "$today" \
      'first(.data[] | select((.attributes.certificateContent | gsub("\\s"; "")) == $content
        and .attributes.expirationDate[:10] > $today) | .id) // empty')
fi
if [[ -n $certificate_id ]]; then
  have "certificate $certificate_id"
elif $check; then
  want "a distribution certificate whose private key is here or in Infisical"
else
  # Never a certificate that is only on the account: its private key lives
  # where it was created.
  rm -f "$p12" "$password_file" "$cer" "$key"
  asc certificates create --certificate-type DISTRIBUTION --generate-csr --force \
    --key-out "$key" --csr-out "$state/distribution.csr" --output json >"$state/certificate.json" ||
    die "certificate not created (Apple allows a team only a few distribution certificates; revoke an unused one)"
  jq -r .data.attributes.certificateContent "$state/certificate.json" | openssl base64 -d -A >"$cer"
  certificate_id=$(jq -r .data.id "$state/certificate.json")
  log "Created certificate $certificate_id"
fi
if [[ -n $certificate_id && ! -s $p12 ]]; then
  printf '%s' "$(openssl rand -hex 24)" >"$password_file"
  # Legacy encoding: macOS "security import" rejects the modern one.
  asc certificates export --certificate "$cer" --private-key "$key" \
    --password-file "$password_file" --p12-out "$p12" --p12-encoding legacy >/dev/null
fi

log "App Store provisioning profile"
profile_name="$bundle_id App Store $certificate_id"
profile_id=''
if [[ -n $bundle && -n $certificate_id ]]; then
  profile_id=$(asc profiles list --name "$profile_name" --profile-type IOS_APP_STORE \
    --profile-state ACTIVE --paginate --output json |
    jq -r --arg name "$profile_name" --arg today "$today" \
      'first(.data[] | select(.attributes.name == $name
        and .attributes.expirationDate[:10] > $today) | .id) // empty')
fi
if [[ -n $profile_id ]]; then
  have "$profile_name"
elif $check; then
  want "a profile for $bundle_id and this certificate"
else
  profile_id=$(asc profiles create --name "$profile_name" --profile-type IOS_APP_STORE \
    --bundle "$bundle" --certificate "$certificate_id" --output json | jq -r .data.id)
  log "Created $profile_name"
fi
if ! $check; then
  asc profiles download --id "$profile_id" --output "$profile" --overwrite >/dev/null
  team_id=$(asc profiles inspect --path "$profile" --output json | jq -r .teamId)
fi

log "App record"
find_app() {
  asc apps list --bundle-id "$bundle_id" --output json |
    jq -r --arg id "$bundle_id" 'first(.data[] | select(.attributes.bundleId == $id) | .id) // empty'
}
app_id=$(find_app)
if [[ -n $app_id ]]; then
  have "app $app_id"
elif $check; then
  want "an app record for $bundle_id (a run creates it when APPLE_ID is set)"
else
  [[ -n ${APPLE_ID:-} ]] ||
    die "no app record for $bundle_id: set APPLE_ID, or create it in App Store Connect, then run again"
  # No automatic rename: a taken name should be chosen again, not suffixed.
  asc web apps create --name "$name" --bundle-id "$bundle_id" --sku "$bundle_id" \
    --apple-id "$APPLE_ID" --auto-rename=false >&2
  app_id=$(find_app)
  [[ -n $app_id ]] || die "the app record is not visible yet: run again"
  log "Created app $app_id"
fi

log "TestFlight group"
group=Internal
has_group=false
if [[ -n $app_id ]]; then
  groups=$(asc testflight groups list --app "$app_id" --internal --paginate --output json)
  has_group=$(jq --arg name "$group" 'any(.data[]; .attributes.name == $name)' <<<"$groups")
fi
if $has_group; then
  have "$group"
elif $check; then
  want "the $group group"
else
  asc testflight groups create --app "$app_id" --name "$group" --internal --access-all-builds >/dev/null
  log "Created the $group group"
fi

if $check; then
  log "$missing missing; nothing was changed"
  exit 0
fi

if [[ -n $tester ]]; then
  # Internal groups take only App Store Connect users with access to the app.
  asc testflight testers add --app "$app_id" --email "$tester" --group "$group" >/dev/null ||
    echo "warning: $tester was not added to $group" >&2
fi

log "Infisical"
b64() { openssl base64 -A -in "$1"; }
secrets=$state/secrets.env
trap 'rm -f "$secrets"' EXIT
cat >"$secrets" <<EOF
ASC_KEY_ID=$ASC_KEY_ID
ASC_ISSUER_ID=$ASC_ISSUER_ID
ASC_PRIVATE_KEY_B64=$(b64 "$ASC_PRIVATE_KEY_PATH")
ASC_APP_ID=$app_id
APPLE_TEAM_ID=$team_id
IOS_BUNDLE_ID=$bundle_id
IOS_DISTRIBUTION_P12_B64=$(b64 "$p12")
IOS_DISTRIBUTION_P12_PASSWORD=$(cat "$password_file")
IOS_PROVISIONING_PROFILE_B64=$(b64 "$profile")
EOF
infisical secrets set --file "$secrets" "${infisical_args[@]}" >/dev/null
log "Stored $(cut -d= -f1 "$secrets" | paste -sd' ' -)"
log "Signing files stay in $state: the team's next app reuses the certificate"
