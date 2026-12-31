# TestFlight publishing

The TestFlight workflow archives and uploads Claw when `master`, the default
branch, receives a push. It can also be run manually against `master`.
Pull requests do not trigger TestFlight. The separate `CI checks` workflow
validates changes to the CI scripts, workflows and export plist on Ubuntu.
TestFlight runs the same checks before publishing.

Publishing uses GitHub's standard hosted `xcode-27` macOS runner with Xcode 27.3,
matching NetUtils. Configuration checks use hosted Ubuntu. Standard hosted
runners are free for public repositories; see [GitHub's runner reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners).

## Credentials and profiles

The `testflight` GitHub environment permits deployments only from `master`.
It contains these variables:

- `APPSTORE_API_KEY_ID`: App Store Connect team API key ID.
- `APPSTORE_ISSUER_ID`: App Store Connect team issuer ID.

It contains these secrets:

- `APPSTORE_API_PRIVATE_KEY`: The complete `.p8` private key.
- `APPSTORE_CERTIFICATES_FILE_BASE64`: The distribution certificate and private
  key exported as a base64-encoded, password-protected `.p12`.
- `APPSTORE_CERTIFICATES_PASSWORD`: The `.p12` password.

These team credentials are shared with NetUtils and AFT. Credential rotation
must update every repository that uses them. Each hosted release runs on a
fresh VM; the certificate action removes its temporary signing keychain.

The workflow downloads these existing App Store profiles for team `C6L3992RFB`:

| Bundle ID | Profile |
| --- | --- |
| `com.twodayslate.claw` | Claw App Store |
| `com.twodayslate.claw.hottest-widget` | Claw Widget App Store |
| `com.twodayslate.claw.opener-action` | Claw Action App Store |

Keep all three profiles active and ensure they contain the configured
distribution certificate and the `group.com.twodayslate.claw` App Group.
The app and widget also share the existing Keychain access group. The workflow
downloads profiles; it does not renew them.

`Configuration/TestFlightSigning.xcconfig` applies distribution signing only
to the app and its extensions. The publishing workflow supplies this override
to Xcode without changing normal local signing settings.

## Versions and testers

Releases are serialized, with up to 100 pending runs queued without replacing
one another. GitHub cancels additional runs when that queue is full.

The build number uses the UTC year and the TestFlight workflow's
`GITHUB_RUN_NUMBER`. For example, run 100 in 2027 builds `2027.100`.
The app, widget and action extension share the same build number.
The marketing version stays in the project.

The App Store Connect CLI checks both processed and in-flight builds.
Publishing stops if the lookup fails or an equal or newer build exists.
Rerunning a job keeps its run number. If a build was already uploaded,
start a new TestFlight workflow on the default branch for a fresh number.

What to Test starts with “Bug fixes and improvements.” followed by a blank
line and one abbreviated commit ID per line, oldest first. The upload omits
commit messages and build links.

The list includes all commits since the last
confirmed upload on `master`, including merged branches. Pushes and manual runs
count only when the upload step succeeded. The most recent upload completion
time across all attempts determines the previous build. If an older run ships
again, the next release includes any changes missing from that build.
This also applies when the histories diverge. If the most recent upload
commit cannot be resolved, publishing stops. A failed or canceled upload
leaves its commits for the next build. Rebuilding the same
or an earlier revision uses only the opening sentence. With no prior upload, the
first build uses all available history.

Git starts with seven characters per ID and extends ambiguous prefixes.
If the list exceeds TestFlight’s 4,000 UTF-16 code unit limit, the workflow
asks Git for shorter unique IDs, down to a minimum of four characters.
If the list still exceeds the limit, only the newest complete IDs appear in
TestFlight. The Actions summary reports how many fit. When storage is
available, the `testflight-release-notes` artifact contains the complete ID
list in `all-commits.txt` and the submitted text in `testflight.txt`.

The upload waits for processing and makes the build available to the existing **App Store
Connect Users** internal group. Export compliance comes from the app's existing
`ITSAppUsesNonExemptEncryption = false` declaration. The upload action leaves
its optional encryption update unset, avoiding Apple's duplicate-value error.
External Beta App Review and production App Store submission remain manual.

Failure logs are uploaded as a best-effort artifact. Artifact storage limits
do not block publishing.

## Validation

The [apple-ci package](https://github.com/twodayslate/apple-ci) tests build numbers, release history, job-local Xcode selection and upload guards. Dependabot groups the pinned actions and reusable validation workflow into one weekly update PR when a new version is available.

```sh
actionlint -ignore '^unexpected key "queue" for "concurrency" section\.'
plutil -lint Configuration/TestFlightExportOptions.plist
```

The actionlint exception is needed because version 1.7.12 predates GitHub's
`concurrency.queue` field. Its custom-label configuration recognizes the hosted
`xcode-27` image; it does not configure a self-hosted runner.

Archive/export validation does not run the app or contact Lobsters. Run any
application or integration tests against the documented local Lobsters server.

## Shared signing and archives

The workflow stages each bundle’s profiles with `apple-ci/actions/download-profiles` and builds the signed IPA with `apple-ci/actions/archive-testflight`. Profile names, the team and target-specific signing settings stay in `Configuration/TestFlightExportOptions.plist` and `Configuration/TestFlightSigning.xcconfig`. The shared action validates profile contents and exported bundle versions, and removes its installed profiles and temporary signing keychain after export, failure or handled cancellation. This dedicated runner uses `queue: false`; the signing lock still covers the complete archive and cleanup.
