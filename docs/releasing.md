# Releasing to TestFlight

`scripts/testflight-release.sh <build-number>` does a whole TestFlight release: it checks provenance, archives, signs, verifies and uploads one build, waits until App Store Connect has processed it, and makes it installable for the tester. Its App Store Connect access comes from CortexKit's vault: a signed program on this computer gets a short-lived token for each request, so no Apple key lies in a file.

A TestFlight release doesn't wait for the full suite: a build ships as soon as it archives, and the commit it ships lands on `main` once the suite has passed on it (see [CONTRIBUTING.md](../CONTRIBUTING.md#landing-on-main)). A failure there is fixed forward in the next build.

## Prerequisites

**Machine.** macOS with Xcode at `/Applications/Xcode.app` (the release script selects that path itself), `xcodegen`, and `python3` 3.9 or later.

**The transport SDK's checkout.** The `subconscious` repository, checked out in the same parent directory as this one (`../subconscious` from this repository's root). The app builds the SDK from source there. The checked-out SDK commit must be on `master` at the SDK's origin.

**The uploader.** `AlfonsoUploader.app`, built and installed with `scripts/release-vault/native/build-uploader.sh` and approved once for read access to the App Store Connect credential in the vault; see [its README](../scripts/release-vault/native/README.md). The release accepts it only with the expected signature, and it never falls back to a key file.

**App and tester.** The app's id and the tester to assign come from `ASC_APP_ID` and `ASC_TESTER_EMAIL`. The id has a default, this app's own. The tester's address is also read from `git config alfonso.testerEmail`.

**Signing.** An Apple Distribution certificate in the keychain, and three App Store provisioning profiles: for the app (`io.cortexkit.alfonso`), the notification extension (`io.cortexkit.alfonso.notifications`) and the share extension (`io.cortexkit.alfonso.share`). The profiles must grant the shared keychain access group, the production `aps-environment` and time-sensitive notifications. Name them with `ASC_PROFILE`, `ASC_EXTENSION_PROFILE` and `ASC_SHARE_PROFILE` if they differ from the defaults.

**App record.** The app must already exist in App Store Connect. Apple's API cannot create one; that is a one-time step in the web interface.

**License list.** `Alfonso/Resources/THIRD-PARTY-NOTICES.md` must match the packages in the build. The release stops when it was written for other packages (`scripts/licenses.sh pins`). `scripts/licenses.sh check` compares it with a fresh copy, and `scripts/licenses.sh write` makes it again; see [licenses/README.md](../licenses/README.md).

**Source state.** This repository with a clean tree, on any branch: the commit doesn't have to be on `main` yet. The SDK checkout must have no uncommitted changes under `clients/subc-client-swift`. `scripts/check-dependency-state.sh` reports the SDK checkout's state and exits non-zero when it is dirty.

## Check the access first

```sh
scripts/testflight-release.sh --check
```

This only reads. It verifies the uploader's signature, gets a token, reads the app, and prints the published versions, the highest build number of the newest version and the state of the release ledger. It archives, tags and uploads nothing, and works with uncommitted changes.

## Choose the numbers

- **Build number.** Pass it as the only argument. It has no default and must be higher than every build already uploaded for this version, because Apple refuses anything else.
- **Marketing version.** `MARKETING_VERSION` in `project.yml`. It must not sort below a version already on TestFlight, or App Store Connect files the build under an earlier version. The release script checks this against App Store Connect and refuses before uploading.

## Ship a build

```sh
scripts/testflight-release.sh <build-number>
```

The script:

1. refuses uncommitted changes in this repository or the SDK package, and takes the release lock, so two releases never run at once;
2. pins the current app and SDK commits as detached worktrees under `/tmp/alfonso-release`, side by side, and re-runs itself from the pinned app tree, so a push landing mid-release cannot change what is built;
3. runs the offline tests of its App Store Connect code, checks that the release ledger is readable and the build number unused, and reads the app from App Store Connect;
4. checks that the SDK commit is on `master` at the SDK's origin;
5. pushes the app commit to origin as the tag `testflight-<build-number>` and checks what origin's tag names. A tag starts no CI run. It also keeps the shipped commit on origin for good, whether or not it has landed on `main` yet. A tag that already names another commit stops the release; if that build never uploaded, delete the tag (`git push origin :refs/tags/testflight-<build-number>`) and run again;
6. archives a Release build with manual signing and checks that the archive's `CFBundleVersion` equals the build number. `ALFONSO_PRIVATE_APPLE_CHECK=1` compiles the Sign in with Apple comparison on the Diagnostics page into this archive; without it, the comparison is left out;
7. checks the marketing version against App Store Connect, and stops if it cannot read the published versions;
8. exports the `.ipa`, removes the empty build reservation that Xcode makes at Apple while exporting (the upload refuses one it didn't make), keeps the file under `~/.appstoreconnect/exports/` until the upload is confirmed, and verifies its entitlements: the shared keychain group, with the app's own group first; production `aps-environment`; time-sensitive notifications; the extension's access to the shared group; each extension's keychain group list being exactly its own (the notification extension's the shared group only, the share extension's the app's own group only), so neither holds the app-only group; and the `remote-notification` background mode;
9. uploads exactly the verified file through the App Store Connect API. A receipt, `~/.appstoreconnect/upload-<app-id>-<build-number>.json`, records each step before it is sent;
10. appends a line to the provenance ledger `~/.appstoreconnect/alfonso-builds.tsv`: build number, upload time, app commit, SDK commit;
11. checks every 30 seconds for up to 30 minutes until Apple has processed that upload. It follows the receipt to the build, never "the newest build". A question that gets no answer is asked again at the next check. It stops if the build has expired, failed processing, or its status cannot be confirmed;
12. declares export compliance (no non-exempt encryption), only when no declaration is on file. The app answers this itself in its `Info.plist` (`ITSAppUsesNonExemptEncryption`), so normally nothing is left to declare; the vault's key has a role that Apple doesn't let declare it;
13. checks whether the tester already has access, individually or through an internal group. If not, it tries individual assignment, retrying `404` and `409` replies for up to about 14 minutes. It does not change group membership. It succeeds only when it can read the access back and internal testing is active;
14. lists the crash reports testers sent since the previous upload. A failure to read them prints a warning and doesn't change the result.

## Resume an interrupted release

Run the same command again, with the same build number:

```sh
scripts/testflight-release.sh <build-number>
```

- **Before the upload started** there is no receipt, and the release starts over with a new archive.
- **While uploading,** it continues with the kept export and never sends a create or commit request twice whose outcome is unknown; in that case it stops and says what to inspect in App Store Connect. Both checkouts must be at the commits the upload was started from. The script names them if they differ. The SDK checkout is shared, so use worktrees side by side instead of moving it back:

  ```sh
  mkdir -p ../release-resume
  git worktree add --detach "$PWD/../release-resume/alfonso-ios" <app-commit>
  git -C ../subconscious worktree add --detach "$PWD/../release-resume/subconscious" <sdk-commit>
  ../release-resume/alfonso-ios/scripts/testflight-release.sh <build-number>
  ```

  Remove both afterwards with `git worktree remove`.

- **After Apple confirmed the upload,** it only waits for processing, declares, assigns and lists the crash reports. The checkouts may have moved on by then; they only have to be clean. Repeating this for a finished build changes nothing.

Never delete a receipt to get past an error: Apple may already hold that build.

## Verify

- The release script prints `==> uploaded.` and the build's app and SDK commits.
- It then confirms `internal testing active` for the configured tester.
- The new build appears in the TestFlight app on the tester's device.
- After installing the first TestFlight build that switches app launch from SwiftUI to UIKit, swipe Alfonso away once in the app switcher and reopen it so iOS discards the old session and shows the window.
- The provenance ledger's last line names the build and both commits; both commits are on their origins, the app's as `testflight-<build-number>`.
- The full suite passes on the same commit, and `main` fast-forwards to it.

## What cannot be reversed

- **The build number is spent** once the upload is accepted. Apple never accepts it again for that version, even if the build is expired or never installed.
- **An uploaded build cannot be deleted.** It can only be expired in App Store Connect, which the script does not do. Expiring stops new installs.
- **A marketing version on TestFlight** sets the floor for later versions; a lower one is refused by the release script.
- **The export compliance declaration** is recorded on the build.
- **The release tag.** The release pushes `testflight-<build-number>` to origin before archiving.

A release that fails before the upload step leaves nothing behind except the pushed tag, the temporary archive and export under `/tmp`, and possibly the kept export; the staging worktrees are removed on exit. After a later failure, fix the cause and [resume](#resume-an-interrupted-release).

## When the vault or the uploader cannot be used

If the vault or the installed uploader cannot be used, nothing is released until it works again. Restore the uploader or its vault access (see [its README](../scripts/release-vault/native/README.md)), confirm with `scripts/testflight-release.sh --check`, and then release or resume the same build number.

For manual reads, `scripts/asc-api.py` calls an App Store Connect API path and `scripts/testflight-crashes.py` lists crash reports since the newest release, since a given build, or since `--since <ISO time>`; both take their token from the vault.
