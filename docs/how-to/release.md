> status: current (2026-09-11), partial — see "Not yet documented" below

# How to cut a release

**When to use:** bumping the version and preparing a changelog entry before shipping a build.

## What's actually automated today

1. Bump the version in `SmartTubeApp/Config/Base.xcconfig` — `MARKETING_VERSION` (user-facing,
   e.g. `5.1`) and `CURRENT_PROJECT_VERSION` (build number, monotonic integer). These are single
   source of truth once WS1-T1.4's pbxproj wiring lands (see `docs/adr/0001-maintainability-baseline.md`
   for status); until then also check `project.pbxproj` doesn't have a stale hardcoded value.
2. `just changelog` regenerates the `Unreleased` section of `CHANGELOG.md` from Conventional
   Commits since the last tag (`cliff.toml`, WS1-T1.7). Review and edit before committing — it's a
   draft, not a final copy-paste.
3. `just ci` — must pass before tagging.

## TestFlight signing setup

One command creates what is missing at Apple (bundle IDs for the app and its extensions, the App Group,
the app record, certificate, profiles, TestFlight group), stores the secrets in the repository's
Infisical project under `/testflight`, and creates the Infisical sync to GitHub Actions secrets.
Needs `asc` and `infisical` installed, `infisical login`, the repository linked with `infisical init`,
a GitHub connection in Infisical, and the team's App Store Connect API key (see the header of
`scripts/testflight-setup.sh`). Renew yearly, when the certificate and profiles expire; add `--check`
first to see what a run would create.

```sh
APPLE_ID=<apple account email> scripts/testflight-setup.sh \
  --bundle-id com.aaronflorey.smarttube.app --name "SmartTube AF" \
  --extension com.aaronflorey.smarttube.app.SafariExtension \
  --extension com.aaronflorey.smarttube.app.shareextension \
  --extension com.aaronflorey.smarttube.app.downloadwidget \
  --app-group group.com.aaronflorey.smarttube
```

`.github/workflows/testflight.yml` (manual dispatch) archives and uploads. It also reads
`GOOGLE_SERVICE_INFO_IOS_B64`, the base64 of the iOS `GoogleService-Info.plist`; add it to the same
Infisical folder so the sync carries it.

## Not yet documented

Signing, archiving (`xcodebuild archive`), and TestFlight/App Store Connect upload steps are
currently done by hand and have no written runbook anywhere in either repo (checked: no
`archive`/`TestFlight`/`App Store Connect` process doc exists). Whoever runs a release should
write down the actual steps here the next time they do one, rather than this doc guessing at a
generic Apple process that might not match how this project actually ships.
