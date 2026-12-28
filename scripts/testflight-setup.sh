#!/usr/bin/env bash
# Sets up TestFlight for one iOS app, stores what CI needs in Infisical, and
# has Infisical send it to the repository's GitHub Actions secrets.
#
#   testflight-setup.sh --bundle-id com.example.app --name "Example"
#                       [--extension com.example.app.share]... [--app-group group.com.example.app]
#                       [--tester EMAIL] [--check]
#   testflight-setup.sh --all [--check]
#
# Each step looks for its resource before creating it, so running again
# changes nothing that is already in place:
#
#   bundle IDs                App Store Connect, by identifier
#   App Group                 the developer portal, by identifier
#   distribution certificate  this machine's state directory, then the copy
#                             already in Infisical; reused only while the
#                             account still lists it and it has not expired
#   provisioning profiles     App Store Connect, by name
#   app record                App Store Connect, by bundle ID
#   TestFlight group          App Store Connect, by name
#   GitHub sync               Infisical, by repository, environment and folder
#
# --name is the App Store name of a new app record and the name of a new
# bundle ID. --extension, which repeats, is the bundle ID of an app extension:
# it gets a bundle ID and a profile of its own, stored as
# IOS_<LAST PART OF ITS ID>_PROVISIONING_PROFILE_B64. --app-group is an App
# Group that the app and its extensions share. --tester adds an App Store
# Connect user to the internal group. --check reports what exists and what a
# run would create, and changes nothing.
#
# --all runs the setup again for every app this machine has set up, each
# against its own Infisical project, so that all of them hold the certificate
# in the state directory and profiles made for it. Run it after a run has
# created a new certificate. An app is recorded in the state directory's apps
# folder when its setup finishes; delete its file there to leave it out.
#
# Environment:
#   ASC_KEY_INFISICAL_PROJECT_ID
#       The Infisical project that holds the team's App Store Connect API key,
#       as ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_CONTENTS (the .p8 file,
#       base64). ASC_KEY_INFISICAL_ENV (prod) and ASC_KEY_INFISICAL_PATH (/)
#       say where in it. The key is a team key with the Admin role
#       (App Store Connect > Users and Access > Integrations).
#   ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY_PATH
#       The same key from the environment, read only when
#       ASC_KEY_INFISICAL_PROJECT_ID is not set.
#   APPLE_ID
#       Apple Account that creates the app record and sets up the App Group
#       when either is missing: the API key cannot. Prompts for the password
#       and a two-factor code.
#   INFISICAL_ENV (prod), INFISICAL_PATH (/testflight), INFISICAL_PROJECT_ID
#       Where the secrets go. Without a project ID, run from a directory that
#       "infisical init" has linked to the project. The folder holds only
#       these secrets, because the sync sends everything in it to GitHub.
#   INFISICAL_DOMAIN (https://app.infisical.com)
#       The Infisical instance, when it is not Infisical Cloud (US).
#   INFISICAL_GITHUB_CONNECTION_ID
#       The Infisical GitHub connection the sync uses, when the organization
#       has more than one.
#   GITHUB_REPOSITORY
#       owner/name of the repository that receives the secrets, when it is
#       not the "origin" remote of the current directory.
#   STATE_DIR (~/.local/state/testflight-setup)
#       Keeps the signing files and the record of each app that --all runs.
#       Every app on the team shares the certificate.
set -euo pipefail
umask 077

die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*" >&2; }
have() { echo "    found   $*" >&2; }
want() { echo "    missing $*" >&2; missing=$((missing + 1)); }

bundle_id='' name='' app_group='' tester='' check=false all=false missing=0
bundle_ids=()
while (($#)); do
  case $1 in
    --bundle-id) bundle_id=${2:-}; shift 2 || die "--bundle-id needs a value" ;;
    --name) name=${2:-}; shift 2 || die "--name needs a value" ;;
    --extension) bundle_ids+=("${2:-}"); shift 2 || die "--extension needs a value" ;;
    --app-group) app_group=${2:-}; shift 2 || die "--app-group needs a value" ;;
    --tester) tester=${2:-}; shift 2 || die "--tester needs a value" ;;
    --check) check=true; shift ;;
    --all) all=true; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument $1 (see --help)" ;;
  esac
done
if $all; then
  [[ -z $bundle_id$name$app_group$tester && ${#bundle_ids[@]} -eq 0 ]] || die "--all takes no argument but --check"
else
  [[ -n $bundle_id && -n $name ]] || die "--bundle-id and --name are required (see --help)"
  # The app first, then its extensions.
  bundle_ids=("$bundle_id" ${bundle_ids[@]+"${bundle_ids[@]}"})
fi

for tool in asc infisical jq openssl curl; do
  command -v "$tool" >/dev/null || die "$tool is not installed"
done
if [[ -n ${ASC_KEY_INFISICAL_PROJECT_ID:-} ]]; then
  team_key() {
    INFISICAL_PROJECT_ID=$ASC_KEY_INFISICAL_PROJECT_ID infisical secrets get "$1" --plain --silent \
      --env "${ASC_KEY_INFISICAL_ENV:-prod}" --path "${ASC_KEY_INFISICAL_PATH:-/}"
  }
  ASC_KEY_ID=$(team_key ASC_KEY_ID) ||
    die "cannot read the API key from Infisical: run 'infisical login' and check ASC_KEY_INFISICAL_PROJECT_ID, ASC_KEY_INFISICAL_ENV and ASC_KEY_INFISICAL_PATH"
  ASC_ISSUER_ID=$(team_key ASC_ISSUER_ID)
  key_contents=$(team_key ASC_KEY_CONTENTS | tr -d '[:space:]')
  [[ -n $ASC_KEY_ID && -n $ASC_ISSUER_ID && -n $key_contents ]] ||
    die "ASC_KEY_ID, ASC_ISSUER_ID or ASC_KEY_CONTENTS is missing at ${ASC_KEY_INFISICAL_PATH:-/} in the ${ASC_KEY_INFISICAL_ENV:-prod} environment of the API key's Infisical project"
else
  : "${ASC_KEY_ID:?set ASC_KEY_INFISICAL_PROJECT_ID, or ASC_KEY_ID, ASC_ISSUER_ID and ASC_PRIVATE_KEY_PATH (see --help)}" \
    "${ASC_ISSUER_ID:?}" "${ASC_PRIVATE_KEY_PATH:?}"
  [[ -f $ASC_PRIVATE_KEY_PATH ]] || die "no private key at $ASC_PRIVATE_KEY_PATH"
fi

state=${STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/testflight-setup}/$ASC_ISSUER_ID
mkdir -p "$state/apps"
key=$state/distribution.key
cer=$state/distribution.cer
p12=$state/distribution.p12
password_file=$state/distribution.p12.password
today=$(date -u +%Y-%m-%d)

if $all; then
  self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
  shopt -s nullglob
  apps=("$state"/apps/*.json)
  ((${#apps[@]})) || die "no apps recorded in $state/apps: run each app's own command once"
  failed=''
  for app in "${apps[@]}"; do
    field() { jq -r --arg key "$1" '.[$key] // empty' "$app"; }
    log "$(field bundle_id) from $(field dir)"
    args=(--bundle-id "$(field bundle_id)" --name "$(field name)")
    while read -r extension; do
      args+=(--extension "$extension")
    done < <(jq -r '.extensions[]?' "$app")
    [[ -z $(field app_group) ]] || args+=(--app-group "$(field app_group)")
    ! $check || args+=(--check)
    (
      # The directory matters when the app's project comes from "infisical init".
      cd "$(field dir)" || exit
      export INFISICAL_ENV INFISICAL_PATH INFISICAL_PROJECT_ID
      INFISICAL_ENV=$(field env) INFISICAL_PATH=$(field path) INFISICAL_PROJECT_ID=$(field project_id)
      [[ -n $INFISICAL_PROJECT_ID ]] || unset INFISICAL_PROJECT_ID
      exec "$self" "${args[@]}"
    ) || failed+=" $(field bundle_id)"
  done
  [[ -z $failed ]] || die "not finished:$failed"
  exit 0
fi

secrets=$state/secrets.env
fetched_key=''
trap 'rm -f "$secrets" ${fetched_key:+"$fetched_key"}' EXIT
if [[ -n ${ASC_KEY_INFISICAL_PROJECT_ID:-} ]]; then
  fetched_key=$state/AuthKey_$ASC_KEY_ID.p8
  openssl base64 -d -A <<<"$key_contents" >"$fetched_key"
  [[ -s $fetched_key ]] || die "ASC_KEY_CONTENTS in Infisical is not the base64 of a .p8 file"
  unset key_contents
  ASC_PRIVATE_KEY_PATH=$fetched_key
fi
export ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY_PATH

# Only the API key above may authenticate: no profile, token or keychain entry
# left over from another app.
unset ASC_PROFILE ASC_KEY_TYPE ASC_PRIVATE_KEY ASC_PRIVATE_KEY_B64 \
  ASC_BEARER_TOKEN ASC_BEARER_TOKEN_COMMAND ASC_APP_ID
export ASC_BYPASS_KEYCHAIN=1 ASC_CONFIG_PATH="$state/asc-config.json" ASC_TELEMETRY_DISABLED=1

infisical_env=${INFISICAL_ENV:-prod}
infisical_path=${INFISICAL_PATH:-/testflight}
infisical_args=(--env "$infisical_env")
[[ -z ${INFISICAL_PROJECT_ID:-} ]] || infisical_args+=(--projectId "$INFISICAL_PROJECT_ID")
# Prints nothing when the secret does not exist.
stored() { infisical secrets get "$1" --plain --path "${2:-$infisical_path}" "${infisical_args[@]}"; }

# Before anything is created, so a missing Infisical login stops the run here.
stored IOS_DISTRIBUTION_P12_B64 / >/dev/null ||
  die "cannot read Infisical: run 'infisical login', and 'infisical init' in this directory or set INFISICAL_PROJECT_ID"
if ! $check; then
  # Creating a folder that exists can fail, so failures are ignored here: the
  # write at the end reports a folder that is missing.
  parent=/
  IFS=/ read -ra folders <<<"${infisical_path#/}"
  for folder in ${folders[@]+"${folders[@]}"}; do
    infisical secrets folders create --name "$folder" --path "$parent" "${infisical_args[@]}" >/dev/null 2>&1 || true
    parent=${parent%/}/$folder
  done
fi
# A folder that does not exist yet holds nothing.
stored_p12=$(stored IOS_DISTRIBUTION_P12_B64 2>/dev/null) || stored_p12=''

web_ready=false
# One Apple Account sign-in covers every step that the API key cannot do.
web_login() {
  $web_ready && return
  [[ -n ${APPLE_ID:-} ]] || die "set APPLE_ID to your Apple Account email and run again: $1"
  asc web auth login --apple-id "$APPLE_ID" >&2
  web_ready=true
}

log "Bundle IDs"
bundles=()
for identifier in "${bundle_ids[@]}"; do
  bundle=$(asc bundle-ids list --identifier "$identifier" --paginate --output json |
    jq -r --arg id "$identifier" 'first(.data[] | select(.attributes.identifier == $id) | .id) // empty')
  if [[ -n $bundle ]]; then
    have "$identifier"
  elif $check; then
    want "$identifier"
  else
    label=$name
    [[ $identifier == "$bundle_id" ]] || label="$name ${identifier##*.}"
    bundle=$(asc bundle-ids create --identifier "$identifier" --name "$label" --platform IOS --output json |
      jq -r .data.id)
    log "Registered $identifier"
  fi
  bundles+=("$bundle")
done

profile_has_group() { # profile file
  [[ -s $1 ]] && asc profiles inspect --path "$1" --output json |
    jq -e --arg group "$app_group" \
      '(.entitlements["com.apple.security.application-groups"] // []) | index($group) != null' >/dev/null
}

if [[ -n $app_group ]]; then
  log "App Group"
  grouped=true
  for identifier in "${bundle_ids[@]}"; do
    profile_has_group "$state/$identifier.mobileprovision" || grouped=false
  done
  if $grouped; then
    have "$app_group on ${bundle_ids[*]}"
  elif $check; then
    want "$app_group on ${bundle_ids[*]} (a run sets it up when APPLE_ID is set)"
  else
    web_login "the App Group has to be set up"
    find_group() {
      asc web app-groups list --apple-id "$APPLE_ID" --paginate --output json |
        jq -r --arg id "$app_group" 'first(.data[] | select(.identifier == $id) | .id) // empty'
    }
    if group=$(find_group); then
      if [[ -z $group ]]; then
        asc web app-groups create --name "$name" --identifier "$app_group" --confirm \
          --apple-id "$APPLE_ID" >/dev/null
        group=$(find_group)
        [[ -n $group ]] || die "$app_group is not visible yet: run again"
        log "Registered $app_group"
      fi
      for bundle in "${bundles[@]}"; do
        asc web app-groups assign --group "$group" --bundle-id "$bundle" --confirm \
          --apple-id "$APPLE_ID" >/dev/null
      done
      log "Assigned $app_group to ${bundle_ids[*]}"
    else
      # An asc without App Group commands: the developer portal is the only other way.
      cat >&2 <<MSG

This asc cannot set up App Groups. In https://developer.apple.com/account/resources/identifiers/list/applicationGroup:
  1. Add the App Group $app_group, if it is not there yet.
  2. Under Identifiers, open each of these, choose App Groups > Configure, and tick it:
     ${bundle_ids[*]}
MSG
      read -rp "Press Return when it is done. " _ || true
    fi
  fi
fi

log "Distribution certificate"
created_certificate=false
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
  created_certificate=true
  log "Created certificate $certificate_id"
fi
if [[ -n $certificate_id && ! -s $p12 ]]; then
  printf '%s' "$(openssl rand -hex 24)" >"$password_file"
  # Legacy encoding: macOS "security import" rejects the modern one.
  asc certificates export --certificate "$cer" --private-key "$key" \
    --password-file "$password_file" --p12-out "$p12" --p12-encoding legacy >/dev/null
fi

log "App Store provisioning profiles"
for i in "${!bundle_ids[@]}"; do
  identifier=${bundle_ids[$i]}
  bundle=${bundles[$i]}
  profile=$state/$identifier.mobileprovision
  # Apple caps a profile name at 64 characters.
  profile_name="$identifier $certificate_id"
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
    want "a profile for $identifier and this certificate"
    continue
  else
    profile_id=$(asc profiles create --name "$profile_name" --profile-type IOS_APP_STORE \
      --bundle "$bundle" --certificate "$certificate_id" --output json | jq -r .data.id)
    log "Created $profile_name"
  fi
  $check && continue
  asc profiles download --id "$profile_id" --output "$profile" --overwrite >/dev/null
  if [[ -n $app_group ]] && ! profile_has_group "$profile"; then
    # A profile keeps the App Groups its bundle ID had when it was made, so
    # this one is of no use: the next run makes another.
    asc profiles delete --id "$profile_id" --confirm >/dev/null
    rm -f "$profile"
    die "$identifier does not have the App Group $app_group: tick it on that identifier in the developer portal, then run again"
  fi
done
if ! $check; then
  team_id=$(asc profiles inspect --path "$state/$bundle_id.mobileprovision" --output json | jq -r .teamId)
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
  web_login "there is no app record for $bundle_id, and only an Apple Account can create one"
  # No automatic rename: a taken name should be chosen again, not suffixed.
  asc web apps create --name "$name" --bundle-id "$bundle_id" --sku "$bundle_id" \
    --apple-id "$APPLE_ID" --auto-rename=false >&2
  app_id=$(find_app)
  [[ -n $app_id ]] || die "the app record is not visible yet: run again"
  log "Created app $app_id"
fi

log "TestFlight group"
group_name=Internal
has_group=false
if [[ -n $app_id ]]; then
  groups=$(asc testflight groups list --app "$app_id" --internal --paginate --output json)
  has_group=$(jq --arg name "$group_name" 'any(.data[]; .attributes.name == $name)' <<<"$groups")
fi
if $has_group; then
  have "$group_name"
elif $check; then
  want "the $group_name group"
else
  asc testflight groups create --app "$app_id" --name "$group_name" --internal --access-all-builds >/dev/null
  log "Created the $group_name group"
fi

log "GitHub sync"
api=${INFISICAL_DOMAIN:-${INFISICAL_API_URL:-https://app.infisical.com}}
api=${api%/}
api=${api%/api}/api
infisical_api() { # method, path, [JSON body]
  curl -sS --fail-with-body -X "$1" "$api$2" -H "Authorization: Bearer $token" \
    -H 'Content-Type: application/json' ${3:+--data "$3"}
}
# Sets sync_id when Infisical already sends this folder to the repository, or
# connection_id when a run can create that sync, or problem when it cannot.
sync_id='' connection_id='' problem='' owner='' repo='' project_id=${INFISICAL_PROJECT_ID:-}
find_sync() {
  local remote=${GITHUB_REPOSITORY:-} pattern='([^/:]+)/([^/]+)$' dir=$PWD syncs connections
  [[ -n $remote ]] || remote=$(git remote get-url origin 2>/dev/null) || true
  remote=${remote%.git}
  if [[ -n ${GITHUB_REPOSITORY:-} || $remote == *github.com[:/]* ]] && [[ $remote =~ $pattern ]]; then
    owner=${BASH_REMATCH[1]} repo=${BASH_REMATCH[2]}
  else
    problem="this directory has no GitHub remote named origin: run from the app's repository, or set GITHUB_REPOSITORY to owner/name"
    return
  fi
  # The project that "infisical init" linked, found the way the CLI finds it.
  while [[ -z $project_id ]]; do
    if [[ -f $dir/.infisical.yaml ]]; then
      project_id=$(sed -n 's/^[[:space:]]*project-id:[[:space:]]*//p' "$dir/.infisical.yaml" | head -1 | tr -d "\"'")
    elif [[ -f $dir/.infisical.json ]]; then
      project_id=$(jq -r '.workspaceId // empty' "$dir/.infisical.json")
    fi
    [[ $dir != / ]] || break
    dir=$(dirname "$dir")
  done
  [[ -n $project_id ]] || { problem="the Infisical project ID is not known: set INFISICAL_PROJECT_ID"; return; }
  token=$(infisical user get token --silent 2>/dev/null | grep -Eo 'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+' | head -1) || true
  [[ -n $token ]] || { problem="'infisical user get token' gave no token: run 'infisical login'"; return; }
  syncs=$(infisical_api GET "/v1/secret-syncs/github?projectId=$project_id" 2>&1) || {
    problem="Infisical at $api refused to list the project's syncs (set INFISICAL_DOMAIN when that is not your instance): $syncs"
    return
  }
  sync_id=$(jq -r --arg owner "$owner" --arg repo "$repo" --arg env "$infisical_env" --arg path "$infisical_path" '
    first(.secretSyncs[] | select(.destinationConfig.scope == "repository"
      and (.destinationConfig.secretType // "actions") == "actions"
      and (.destinationConfig.owner | ascii_downcase) == ($owner | ascii_downcase)
      and (.destinationConfig.repo | ascii_downcase) == ($repo | ascii_downcase)
      and .environment.slug == $env and .folder.path == $path) | .id) // empty' <<<"$syncs" 2>/dev/null) || {
    problem="Infisical at $api did not answer with a list of syncs (set INFISICAL_DOMAIN when that is not your instance)"
    return
  }
  [[ -z $sync_id ]] || return 0
  connection_id=${INFISICAL_GITHUB_CONNECTION_ID:-}
  [[ -z $connection_id ]] || return 0
  connections=$(infisical_api GET /v1/app-connections/github 2>&1) || {
    problem="Infisical refused to list its GitHub connections: $connections"
    return
  }
  case $(jq '.appConnections | length' <<<"$connections") in
    0) problem="Infisical has no GitHub connection: add one once under Organization Settings > App Connections (https://infisical.com/docs/integrations/app-connections/github), then run again" ;;
    1) connection_id=$(jq -r '.appConnections[0].id' <<<"$connections") ;;
    *) problem="Infisical has several GitHub connections: set INFISICAL_GITHUB_CONNECTION_ID to one of $(jq -r '[.appConnections[] | "\(.id) (\(.name))"] | join(", ")' <<<"$connections")" ;;
  esac
}
find_sync
sync_label="of $infisical_path in $infisical_env to ${owner:-the repository}${repo:+/$repo}"
if [[ -n $sync_id ]]; then
  have "sync $sync_label"
elif $check; then
  want "a sync $sync_label${problem:+ ($problem)}"
elif [[ -n $problem ]]; then
  die "$problem"
fi

if $check; then
  log "$missing missing; nothing was changed"
  exit 0
fi

if [[ -n $tester ]]; then
  # Internal groups take only App Store Connect users with access to the app.
  asc testflight testers add --app "$app_id" --email "$tester" --group "$group_name" >/dev/null ||
    echo "warning: $tester was not added to $group_name" >&2
fi

log "Infisical"
b64() { openssl base64 -A -in "$1"; }
cat >"$secrets" <<EOF
ASC_KEY_ID=$ASC_KEY_ID
ASC_ISSUER_ID=$ASC_ISSUER_ID
ASC_PRIVATE_KEY_B64=$(b64 "$ASC_PRIVATE_KEY_PATH")
ASC_APP_ID=$app_id
APPLE_TEAM_ID=$team_id
IOS_BUNDLE_ID=$bundle_id
IOS_DISTRIBUTION_P12_B64=$(b64 "$p12")
IOS_DISTRIBUTION_P12_PASSWORD=$(cat "$password_file")
IOS_PROVISIONING_PROFILE_B64=$(b64 "$state/$bundle_id.mobileprovision")
EOF
for identifier in "${bundle_ids[@]}"; do
  [[ $identifier != "$bundle_id" ]] || continue
  suffix=$(tr '[:lower:]' '[:upper:]' <<<"${identifier##*.}" | tr -c 'A-Z0-9\n' '_')
  echo "IOS_${suffix}_PROVISIONING_PROFILE_B64=$(b64 "$state/$identifier.mobileprovision")" >>"$secrets"
done
infisical secrets set --file "$secrets" --path "$infisical_path" "${infisical_args[@]}" >/dev/null
log "Stored $(cut -d= -f1 "$secrets" | paste -sd' ' -) at $infisical_path"

if [[ -z $sync_id ]]; then
  # Never deletes: the repository may hold secrets that Infisical does not.
  created=$(infisical_api POST /v1/secret-syncs/github "$(jq -n \
    --arg name "testflight-$(tr '[:upper:]' '[:lower:]' <<<"$repo" | tr -c 'a-z0-9\n' '-')" \
    --arg projectId "$project_id" --arg connectionId "$connection_id" \
    --arg environment "$infisical_env" --arg secretPath "$infisical_path" \
    --arg owner "$owner" --arg repo "$repo" \
    '{name: $name, projectId: $projectId, connectionId: $connectionId, environment: $environment,
      secretPath: $secretPath, isAutoSyncEnabled: true,
      syncOptions: {initialSyncBehavior: "overwrite-destination", disableSecretDeletion: true},
      destinationConfig: {scope: "repository", owner: $owner, repo: $repo}}')" 2>&1) ||
    die "the secrets are stored, but Infisical did not create the sync to $owner/$repo: $created"
  log "Created the sync $sync_label"
fi
log "Infisical sends these secrets to $owner/$repo's GitHub Actions secrets, now and whenever they change"

jq -n --arg bundle_id "$bundle_id" --arg name "$name" --arg dir "$PWD" --arg app_group "$app_group" \
  --arg env "$infisical_env" --arg path "$infisical_path" --arg project_id "${INFISICAL_PROJECT_ID:-}" \
  '$ARGS.named + {extensions: $ARGS.positional[1:]}' --args "${bundle_ids[@]}" >"$state/apps/$bundle_id.json"
log "Signing files stay in $state: the team's next app reuses the certificate"
recorded=("$state"/apps/*.json)
if $created_certificate && ((${#recorded[@]} > 1)); then
  log "The team has a new certificate: run '$0 --all' so its other apps store it too, each with profiles made for it"
fi
