# Connector directory v1 vectors

`replies.json` captures status, headers and exact response bodies from the catalog
worker's connector handlers. `body` is the response's UTF-8 text; `body_hex` is
the raw icon body encoded as lowercase hex. All source data is synthetic.

The two `change_page_*` cases use a limit of 1, starting at an empty directory's
cursor. Continue using each page's `next_cursor`. The snapshot has applied the
deletion and carries the same cursor as the second page. The 410 case is that
same initial feed request after the tombstone has expired.

Regenerate on the [Linux build server used by the deploy gate](../../docs/deploying.md), from `workers/catalog`:

```sh
UPDATE_CONNECTOR_VECTORS=1 bun run vitest run --max-workers=1 --no-isolate test/connectors.test.ts
cd ../../test-vectors/connectors-directory-v1
sha256sum replies.json > SHA256SUMS
```

Without the update flag, the test compares the entire file byte for byte.
