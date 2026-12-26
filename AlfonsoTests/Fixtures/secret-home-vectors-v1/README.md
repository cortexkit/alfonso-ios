# secret-home-v1

The vault's own samples of the `secret.home` query and of the two refusals that
tell a phone the secrets live on another computer.

`secret-home-v1.json` is copied byte for byte from the claustrum repository,
`crates/credentials-module/tests/vectors/secret-home-v1.json`, at tag
`secret-home-vectors-v1` (commit `01f458f7c9cf`, on `master`). Its SHA-256 is
`4853181ddddb6374c6b58dae803f993bc80e8b17f5551b777cd1efd6867de576`, which
`SecretHomeVectorTests` checks before it reads a case.

The vault generates the file from the code that serves its phone channel, so the
app's decode path is compared against the vault's own bytes. Each case carries
its request, the reply's exact bytes as `reply_b64url`, the SHA-256 of those
bytes as `reply_sha256`, and the same reply as JSON for reading. Every reply,
refusals included, arrives wrapped in `result`.

| Case | What it is |
| --- | --- |
| `home.unset.single` | `secret.home` on a computer with no home setting: it keeps the secrets, and names no id. |
| `home.self.named` | `secret.home` on a home whose setting names itself. |
| `home.remote.named` | `secret.home` on a computer whose home is another one, which it names. |
| `list.refused.remote` | Any secret call on a computer that isn't the home: `secret_home_elsewhere`, naming the home. |
| `home.refused.unplaceable` | `secret.home` on a home whose setting names a computer it can't place: `remote_setup_incomplete`. |
| `home.refused.not_phone_route` | `secret.home` from a route whose caller isn't a phone: the uniform `not_found`. |

The tests read the file from this folder in the source tree, so `project.yml`
keeps the folder out of the test bundle: its `README.md` and the sample's name
would collide with other fixtures' files there.
