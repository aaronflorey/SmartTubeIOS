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

[appops](https://github.com/auron-labs/appops) creates what is missing at Apple (bundle IDs, the App
Group, the app record and its tvOS platform, certificate, profiles, TestFlight group), stores the
secrets in the repository's Infisical project under `/testflight`, and has Infisical sync them to
GitHub Actions secrets. [`appops.toml`](../../appops.toml) describes this app; appops's README covers
the per-machine setup.

```sh
appops doctor
appops check      # changes nothing
appops ios setup  # also renews an expired certificate or profile
```

`.github/workflows/testflight.yml` (manual dispatch) archives and uploads iOS, then tvOS. It also reads
`GOOGLE_SERVICE_INFO_IOS_B64`, the base64 of the iOS `GoogleService-Info.plist`; add it to the same
Infisical folder so the sync carries it.

## Not yet documented

Signing, archiving (`xcodebuild archive`), and TestFlight/App Store Connect upload steps are
currently done by hand and have no written runbook anywhere in either repo (checked: no
`archive`/`TestFlight`/`App Store Connect` process doc exists). Whoever runs a release should
write down the actual steps here the next time they do one, rather than this doc guessing at a
generic Apple process that might not match how this project actually ships.
