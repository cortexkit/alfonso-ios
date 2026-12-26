# TestFlight uploader

A small signed macOS app without a window, `AlfonsoUploader.app`. It asks
CortexKit's vault for one short-lived App Store Connect token per request and
hands it to `scripts/asc_client.py`. The Apple key itself stays in the vault.

The uploader enrolls as the fixed consumer `alfonso-ios-release` (display name
"Alfonso TestFlight uploader") for exact read access to one credential,
`tokenkey:appstoreconnect:ckioskey`. It never requests a list, a category or a
fallback credential.

- `Sources/UploaderEnrollment`: the library with the enrollment steps, the
  stored state, the Keychain item and the lock.
- `Sources/EnrollmentCLI`: the commands, the vault connection and the checks on
  the vault's replies.
- `App`: the app project (`project.yml` for XcodeGen) and its entitlements.

## Commands

Exactly these arguments; anything else is refused before anything is opened.

| Command | Talks to the vault | Prints |
| --- | --- | --- |
| `status` | no | the stored state and the public request ID |
| `propose` | at most once | the public request ID |
| `collect` | at most once | the state after it |
| `token <fd>` | once | nothing; the Apple token goes into the pipe `fd` |
| `rehearse` | no | a simulated enrollment in memory |

Output is one JSON line, `{"status":"…"}`, with `"requestId"` where there is
one. A failure prints one fixed word as its status and exits with a non-zero
code. No command prints a token, a secret or the text of an error.

- States: `missing`, `prepared` (stored, but not yet acknowledged by the vault),
  `proposed`, `pending`, `approved`, `denied`, `recovery_required`. `status`
  exits with 0 for every state it could read. `propose` and `collect` exit with
  0 only for `proposed`, `pending` and `approved`. `token` needs `approved` and
  prints any other state as its failure.
- Failures: `failed`, `keychain_entitlement_missing`, `keychain_locked`, `invalid_arguments`,
  `invalid_pipe`, `vault_unavailable` (no service, no answer in time, or a
  transport error), `vault_refused` (an answer without the token asked for),
  `pipe_closed` (the reader left or did not empty the pipe).

**The service.** The connection file is always
`~/.local/share/cortexkit/run/subc-connection.json`, below the home folder from
the user database. No environment variable, argument or working directory can
choose another. The Swift client refuses a file that another user owns or can
read, and any address that is not a numeric loopback address. Connecting,
opening the route and the request get 15 seconds each. A `propose` or `collect`
request that runs out of time counts as a lost reply.

**`token`.** `fd` must be 3 or higher and the writing end of an unnamed pipe.
The command reads the state under the lock and releases the lock before it asks
the vault, so parallel uploads do not fail each other; it never changes the
state. It asks `credential.get_scoped` with `min_ttl_ms` 300000 and accepts only
the exact credential id, the one host `api.appstoreconnect.apple.com`, a bearer
`authorization` header, an expiry at least two minutes ahead, and a three-part
token of at most 4096 bytes. Fields it does not use are ignored.

## Build, check and install

```sh
scripts/release-vault/native/build-uploader.sh          # build, check, install
scripts/release-vault/native/build-uploader.sh --check  # check the installed app only
```

The script generates the Xcode project, builds Release with the team's
automatic signing, checks the result, and installs it at
`~/Library/Application Support/Alfonso Release/AlfonsoUploader.app` by swapping
the bundle in one rename. It never runs the uploader. It needs the
`subconscious` checkout beside this repository, at commit `f9f3ec2df` or later.
It does not let Xcode change the team's Apple account. If the development
profile is missing or has expired, open the generated project in Xcode once to
renew it.

The check requires:

- a valid signature by team `5R5846NBPW` for `io.cortexkit.alfonso.release-uploader`,
  and the hardened runtime;
- the uploader's own Keychain group and no other;
- `com.apple.application-identifier` and `com.apple.developer.team-identifier`,
  because macOS grants the Keychain group only when both match the
  provisioning profile;
- no `com.apple.security.get-task-allow`. Xcode adds it to a development build
  unless `CODE_SIGN_INJECT_BASE_ENTITLEMENTS` is `NO`. With it, any program of
  the same user could attach to the uploader and read its tokens from memory,
  hardened runtime or not.

`scripts/asc_client.py` verifies the installed app with `codesign` and the same
requirement before the first request of each process. It refuses symbolic links
and has no other source for a token.

## Library operations

- `propose`: stores a fresh 32-byte secret from `SecRandomCopyBytes`, then
  proposes the SHA-256 of those raw bytes. Once the vault replies, it stores
  the vault's request ID. If that reply never arrives, the next `propose`
  resends the proposal with the same secret.
- `collect`: drops the secret from storage, then polls exactly once. An
  explicit pending reply restores the secret. Denied is terminal. A valid
  approval stores the token without the secret. Every other outcome (a lost
  reply, a refused reply, or a failed write) is `recovery_required`, and no
  later run polls again.

## Local state

- **Keychain:** one generic password item in the data protection Keychain.
  Service `org.cortexkit.alfonso-ios-release.enrollment`, account
  `alfonso-ios-release`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
  (a release also uploads while the screen is locked), not synchronizable, in the uploader's own Keychain group
  `5R5846NBPW.io.cortexkit.alfonso.release-uploader`. The item is created with
  `SecItemAdd`, then replaced in place with `SecItemUpdate`. It is never
  deleted.
- **Lock:** `~/.alfonso-ios-release-enrollment/enrollment.lock`. The home
  directory comes from the user database, not `HOME`. The lock is an
  exclusive `flock`. `propose` and `collect` hold it for the whole run and fail
  at once if it is taken. `status` and `token` hold it only while they read the
  state, and wait up to 5 seconds for it.

## Signing prerequisite

The data protection Keychain is available to a command-line tool only when the
tool is signed with a keychain access group entitlement, that is, an
application identifier backed by a provisioning profile. Without it, every
Keychain call fails with `errSecMissingEntitlement`. The helper then reports
`keychain_entitlement_missing` and changes nothing. There is deliberately no
fallback to the legacy file keychain, because it ignores the accessibility
setting.

## Tests

The tests are synthetic. They use a fake store, stand-ins for the Security
functions, the real file lock in scratch folders, and a fake vault on a loopback
port with an invented key. No test touches a real Keychain, the installed
service, the network or the home directory. `swift test` reports the results of
the two test targets separately.

```sh
cd scripts/release-vault/native
swift test --jobs 2
cd ../../..
python3 -B scripts/test-asc-release.py       # asc_client.py, among others
python3 -B scripts/test-build-uploader.py    # the build script, without a build
```

`Tests/EnrollmentCLITests/Fixtures/token-key-v1` holds two of the vault's
recorded reply samples, copied unchanged from claustrum's tag `token-key-v1.1`
(`crates/credentials-module/tests/fixtures/token-key-v1`). A test compares their
SHA-256 values.

In a sandboxed shell, SwiftPM's own sandbox cannot start. Add
`--disable-sandbox -Xswiftc -disable-sandbox` in that case.
