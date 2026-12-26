# Licenses of other people's work in the app

The app shows and carries the license text of everything in it that other people wrote. The file is
`Alfonso/Resources/THIRD-PARTY-NOTICES.md`. Never edit it by hand:

```sh
scripts/licenses.sh write   # make it again, about one minute
scripts/licenses.sh check   # compare it with a fresh copy
scripts/licenses.sh pins    # fast: was it written for today's Package.resolved? scripts/prepush.sh runs this
```

`write` and `check` need Python 3.11 or later, Rust through rustup, and checkouts of `commons`, `occipital`, `avatar`
and `mermaid-kit` beside this repository. They read the commits from `Package.resolved` out of those repositories and
leave their checkouts alone. The first run downloads `cargo-about` into `~/Library/Caches/alfonso-licenses`.

Naming too much is fine, naming too little isn't.

## What comes from where

- **Rust code** in occipital, avatar and mermaid-kit, and in `Packages/SignedKit` of this repository: the notices
  program in `cortexkit/commons` finds it. The script names the program's commit in one place, `NOTICES_COMMIT`.
- **Everything else** is in `components.json`, by hand, with the texts beside it. Each text is an unchanged copy of the
  file at the version that `source` names. For parts of files, it is the license comment at the top of the file.
- `written-for.json` is made by `write`. It records what the list was written for, so that `pins` can tell when that
  has changed.

Our own packages, such as the transport SDK, aren't listed.

## When a Swift package moves

`write` refuses until an entry's `source` names the new commit. Before you change it:

1. Read the package's license file to its end. GoogleUtilities, for example, has a second license at the bottom.
2. Search its sources for other copyright lines and `third_party` folders.
3. Update version, `source` and text of every entry that belongs to the package.

### WebRTC

`stasel/WebRTC` ships a built library whose own license names only WebRTC. Every entry with a `webrtc-` text file is
in that library, and all of them have to be looked at again for a new version:

1. Download `WebRTC-M<version>-dSYM.zip` from the release. `dwarfdump --uuid` must print the same UUID for its
   `WebRTC-ios-arm64.dSYM` and for the library in the app.
2. `dwarfdump --show-sources` on it lists every source file and header in the library. Look at each `third_party`
   folder, also nested ones, and search the files' headers for other copyright lines.
3. The release names WebRTC's commit. The `DEPS` file there pins most third-party sources. Those without a pin of their
   own come from `chromium/src/third_party` at the commit that `DEPS` names. Take the texts from there.
4. Compare the result with Google's list in `tools_webrtc/libs/generate_licenses.py` at the same commit. Google's list
   leaves some out: `vector`, `utf8_range`, Ryu, the files that come from Chromium, and the crates inside Rust's
   standard library.

## Marks

The model providers' logos come from models.dev. Each logo remains the trademark of its owner. The app shows a logo
only to name the provider whose model it is; this implies no endorsement. The same goes for the GitHub and Google marks
on the sign-in buttons, which have no license text.
