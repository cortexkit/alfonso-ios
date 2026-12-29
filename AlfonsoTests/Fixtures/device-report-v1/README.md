# Device report samples

`vectors.json` captures requests and replies from the real `/v1/device/report` route in the
Workers test runtime. The names and text are invented. The test substitutes its own enrolled
device token for `<device-token>`. A `trailing_spaces` field instructs the reader to append
that many ASCII spaces to the request body; it keeps the oversized request sample compact.

The repeat changes the words but keeps the initial request's ID. The daily-limit reply is
from an account that has stored 20 reports at 01:00 UTC. The unavailable reply comes from
the real report store with its table removed in the isolated test database.

To regenerate, run `UPDATE_DEVICE_REPORT_VECTORS=1 bunx vitest run test/device-report.test.ts --max-workers=1 --no-isolate -t 'captures the report'`
from `workers/rendezvous` in the Linux test checkout, then run `sha256sum vectors.json > SHA256SUMS`
in this directory.
