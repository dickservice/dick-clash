# Errors

Command failures and integration errors.

---

## 2026-10-21

- A parallel tool call used an empty JSON key instead of `command` for `go vet`; the corrected command passed. Use the exact tool schema when batching independent checks.
- Two read attempts used sibling paths for fork-local `.learnings` and fork reports; the canonical layout is `.learnings/` under `fork`, while lifecycle reports are under the sibling `flclash-diff/reports/` directory.
- Expanded JNI string-failure fixture initially aborted because the test did not reset its `delete_local_calls` counter before the callback scenario. Reset the fixture state between injected failure cases; the corrected arm64-v8a and x86_64 runs passed.
