# plan.prices for phones

The operation `plan.prices` of Model Catalog (module `fusiform`), on the management
surface. A phone sends `{"method": "plan.prices", "params": {}}`; the answer is
`{"result": <what the tool plan.prices answers>}`. The plans are in `result.prices`.

- `every-plan.json`: every plan in the catalog, as served.
- `no-plans-at-that-time.json`: an empty list, for an instant before the first plan.
- `refusals.json`: refusals come as an error with `code` and `message`, without `result`.
  Go by the code, not by the message. `unavailable` is worth another try later.

Every answer with plans carries `trust_id`. An answer without one comes only from a
Model Catalog older than 22 December 2026, so a reader that has seen an id may ignore it.
