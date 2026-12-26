# enroll-flow-v1

`enroll-flow.json` and `README.md` are copied byte for byte from the account
service's repository (cortexkit-cloud), folder
`test-vectors/device-approval-server/`, at the annotated tag
`enroll-flow-vectors-v1`. The tag object is
`a9a987125da149bcc0adb080036b921a4f527861` and it points at commit
`43f0fb2a539ed399d86e658b0334a21976cc4fae`.

`enroll-flow.json` has SHA-256
`8556df675150789cf3139df97206e5e23171e00aaf59a2aaea25636b321c24f1`.
`SHA256SUMS` lists the digests of both copied files. `EnrollFlowTests` pins
those digests and checks that the tag in the cortexkit-cloud checkout still
names the same tag object.

The files are the joining phone's side of device approval: a new phone
enrolls, waits for another device on the account to approve it (or for the
48-hour wait to pass), collects its device token, refreshes its enrollment
token or withdraws its request. The copied `README.md` describes each case
and how the recording differs from production.

This file is the only one here not copied from cortexkit-cloud.
