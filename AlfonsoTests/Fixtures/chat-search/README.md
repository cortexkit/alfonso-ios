# Chat history search reference samples

This directory is copied byte for byte, including its README and
SHA256SUMS. The tests read it from the source tree, not the app bundle.

- `mc-app-read-samples-v2`: Magic Context tag `mc-app-read-samples-v2`,
  annotated tag object `ad5580bb49b563994ec7e1916e5423a376f797d1`, commit
  `db6b3e86f6984c6de0c6c3967cef76e9e30efc89`, from
  `crates/mc-module/testdata/app-read-samples`.

Its SHA256SUMS was checked before use. That file's own SHA-256 digest is pinned
in `ChatHistorySearchTests`. Magic Context v1 remains beside these samples
for the existing details-page vector tests. Search tests wrap the payload
samples in the management `result` envelope before using the real transport
decoder.

Request comparisons use sorted-key JSON bytes (ignoring only the recordings'
trailing newline and indentation). This checks the entire request object,
not a hand-picked subset of keys.
