These are synthetic scenarios from `crates/mail-page/tests/behaviour/pages.rs` in `alfonso-rules` at
`856092c191a53fe9bc07b61a6ab4252e1d2892f9`. The event tapes were captured from the crate's test app
with `Device::IPhone`. `iphone.txt` is its English golden output; the two approval-standing sentences
that say “this phone” upstream say “this iPhone” here, and three sentences are those of 0.61.0.

Each case names a page in the golden and indexes the shared array of `[steady, wall, event]` steps.
Button and address positions and the end-of-boxes marker refer to the current page; the bridge test
replaces them with the numbers it actually received before replaying the event. The other steps are
inputs to the bridge, including the test services' reply bodies as text.
