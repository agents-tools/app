# Releasing Agents App

GitHub Releases distributes a universal ZIP for Apple silicon and Intel Macs running macOS 15 or later. The release links a SHA-256 checksum alongside the ZIP. From the directory containing both files, pass the downloaded `.sha256` file to `shasum -a 256 -c`.

## Repository setup

- Restrict the GitHub Actions `production` environment to deployments from `master`.
- Set environment variables `APPLE_TEAM_ID` and `DEVELOPER_ID_SIGNING_IDENTITY` to the team and complete Developer ID Application identity.
- Set environment secrets `DEVELOPER_ID_P12_BASE64` and `DEVELOPER_ID_P12_PASSWORD` for that certificate and its private key. Set `ASC_API_KEY_P8_BASE64`, `ASC_API_KEY_ID`, and `ASC_API_ISSUER_ID` for a Team App Store Connect API key allowed to notarize the app. The application uses hardened runtime and requires no provisioning profile for this distribution.
- The [GitHub-hosted Xcode 27 image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) supplies the compiler and macOS SDK. Use its selected Xcode version to resolve [Agents Core](https://github.com/agents-tools/agents-core) when updating the dependency. Commit the Xcode workspace's `Package.resolved` alongside the project pin. The pinned Core commit must be available in the public repository before the app check or release build.

## Verify account interoperability before release

Use an authorized disposable macOS account and disposable provider logins. Verify the universal Developer ID application signed through `Scripts/package-release.sh` against the Homebrew or source-built `agents` CLI. Record the app build, signing identity, CLI revision and provider for each result. Keep credential values out of the evidence.

1. Save a desktop login with `agents credentials app save`. Switch to it in **Accounts → Credentials** and roll back. Repeat with the app saving and the CLI switching and rolling back.
2. Verify active login metadata and default CLI behavior after each change. Exercise optional desktop reload and verify that independent CLI sessions block switching. Check Claude Desktop separately before claiming session support.
3. Check for Keychain access refusals, ACL differences and any Touch ID or other interaction prompts in both directions. Repeat after replacing the signed app. Require prompt-free access for the authorized test items and safe refusal where access requires interaction.
4. Confirm that removing a login leaves a same-named CLI profile intact and vice versa. Check that usage observations remain separate. Remove disposable test data through its owning tools.

## Publish

1. Confirm the accepted release commit is the tip of `master` and its **Check** workflow passed on the master-branch push. Check the app target's Release `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `Agents.xcodeproj`.
2. After the owner approves the tag, create and push the annotated tag formed by prefixing the marketing version with `v` at the exact accepted commit. Keep published tags fixed.
3. Dispatch the **Release** workflow on `master` with the `publish` operation, tag, and full tagged source SHA. The dispatch commit must descend from the tagged source. The workflow allows differences in the release workflow, its three scripts, and this release guide. It checks the remote tag and requires a successful **Check** from a push to `master` for both the tagged commit and dispatch commit before the protected job starts.
4. The production job archives both architectures from a detached checkout of the tagged source using its committed package lock. The release scripts run from the master dispatch checkout. The job signs with Developer ID and a secure timestamp, notarizes with the Team API key, and staples and verifies the app extracted from the final ZIP. It preserves the signed ZIP, checksum, source SHA, tag object SHA, and packaging commit SHA before creating or completing a draft release. It then verifies the unauthenticated public downloads against that candidate.

Record the signing run ID with the release. To complete an interrupted publication after the candidate was preserved, dispatch `publish` with that run ID as `candidate_run_id` from a master commit that meets the same release-file and check requirements. Existing assets must match the preserved candidate.

For a published release, dispatch `verify-public` on `master` with the original signing run ID, tag, and full tagged source SHA. The read-only job verifies the original run and packaging commit against the preserved candidate, even after new product commits land on `master`. Verification requires the signing run’s artifact to still be available.

## Update distribution and discovery

1. Once the stable release is public, check the
   [tap updater](https://github.com/agents-tools/homebrew-tap/actions/workflows/update-releases.yml).
   Its hourly or manual run verifies the universal ZIP and checksum and proposes
   the version and digest in the [cask](https://github.com/agents-tools/homebrew-tap/blob/master/Casks/agents-app.rb).
   Follow the update PR through its macOS installation check. The updater merges
   the verified revision on a subsequent run after the required checks pass.
   Confirm that `brew install --cask agents-tools/tap/agents-app` installs
   the published version and the app opens.
2. Check the App entry in the
   [organization catalog](https://github.com/agents-tools/.github/blob/master/profile/catalog.json)
   and the rendered [public profile](https://github.com/agents-tools).
   Update the catalog when product details or the installation route change.
   When the catalog changes, regenerate the
   [member dashboard](https://github.com/agents-tools/.github-private/blob/master/profile/README.md)
   from the accepted catalog revision using the private repository's
   [local regeneration procedure](https://github.com/agents-tools/.github-private#local-regeneration).
   Run each profile's checks and confirm that the rendered links reach the App.
3. Check the install instructions and release link on the
   [agents website](https://agents-tools.github.io/). When the App README or
   catalog changes, refresh the site's pinned sources through its
   [source update procedure](https://github.com/agents-tools/agents-tools.github.io#content-sources).
   Run the site checks and verify the deployed page after publication.

Record the release and tap revisions and the profile and website verification
results with the release. Follow each repository's review and authorization
flow for its publication.
