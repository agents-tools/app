# Releasing Agents App

GitHub Releases distributes a universal ZIP for Apple silicon and Intel Macs running macOS 15 or later. The release links a SHA-256 checksum alongside the ZIP. Run `shasum -a 256 -c Agents-App-0.1.0-universal.zip.sha256` from the directory containing both files to verify the first release.

## Repository setup

- Restrict the GitHub Actions `production` environment to deployments from `master`.
- Set environment variables `APPLE_TEAM_ID` and `DEVELOPER_ID_SIGNING_IDENTITY` to the team and complete Developer ID Application identity.
- Set environment secrets `DEVELOPER_ID_P12_BASE64` and `DEVELOPER_ID_P12_PASSWORD` for that certificate and its private key. Set `ASC_API_KEY_P8_BASE64`, `ASC_API_KEY_ID`, and `ASC_API_ISSUER_ID` for a Team App Store Connect API key allowed to notarize the app. The application uses hardened runtime and requires no provisioning profile for this distribution.
- The [GitHub-hosted Xcode 27 image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) supplies the compiler and macOS SDK. Use its selected Xcode version to resolve [Agents Core](https://github.com/agents-tools/core) when updating the dependency. Commit the Xcode workspace's `Package.resolved` alongside the project pin. The pinned Core commit must be available in the public repository before the app check or release build.

## Publish

1. Confirm the accepted release commit is the tip of `master` and its **Check** workflow passed on the master-branch push. Check the app target's Release `MARKETING_VERSION` in `Agents.xcodeproj`. For the first release it is `0.1.0`.
2. After the owner approves the tag, create and push the annotated `v0.1.0` tag at the exact accepted commit. Keep published tags fixed.
3. Dispatch the **Release** workflow on `master` with the `publish` operation, tag, and full tagged source SHA. The dispatch commit must descend from the tagged source. The workflow allows differences in the release workflow, its three scripts, and this release guide. It checks the remote tag and requires a successful **Check** from a push to `master` for both the tagged commit and dispatch commit before the protected job starts.
4. The production job archives both architectures from a detached checkout of the tagged source using its committed package lock. The release scripts run from the master dispatch checkout. The job signs with Developer ID and a secure timestamp, notarizes with the Team API key, and staples and verifies the app extracted from the final ZIP. It preserves the signed ZIP, checksum, source SHA, tag object SHA, and packaging commit SHA before creating or completing a draft release. It then verifies the unauthenticated public downloads against that candidate.

Record the signing run ID with the release. To complete an interrupted publication after the candidate was preserved, dispatch `publish` with that run ID as `candidate_run_id` from a master commit that meets the same release-file and check requirements. Existing assets must match the preserved candidate.

For a published release, dispatch `verify-public` on `master` with the original signing run ID, tag, and full tagged source SHA. The read-only job verifies the original run and packaging commit against the preserved candidate, even after new product commits land on `master`. Verification requires the signing run’s artifact to still be available.
