# Learnings

Corrections, insights, and knowledge gaps captured during development.

**Categories**: correction | insight | knowledge_gap | best_practice

## 2026-10-21

- Current-source reconciliation must follow the newest AOT evidence and current tests, not the priority list in an older audit. In this continuation, bootstrap alerts, periodic expiry checks, dedicated traffic reset, cache persistence, and URL-based logout cleanup were already implemented; only the expiry-error policy remained a report-level difference.
- Keep architectural JavaScript gaps explicit. A synchronous per-evaluation QuickJS API cannot safely emulate AOT timer/XHR/fetch callback retention without a persistent runtime owner, cancellation contract, and disposal semantics.

---

## 2026-10-22

- APK comparisons must bind target/comparator/candidate roles to actual file hashes. `decoded-fl` is the original FlClash comparator, not the rebuilt fork; comparing it as the candidate produced false authority/action/scheme gaps. Extract the actual candidate manifest and normalize resource IDs to names before structural comparison.
- ZIP filename searches cannot establish absence of Android string resources: the values are compiled into `resources.arsc`. Inspect the compiled resource table. This audit found Firebase string symbols in the candidate/original despite no matching ZIP resource filenames; neither resource absence nor retained Firebase components proves runtime telemetry policy.
- Equal signing-certificate DN text does not mean equal signing keys. The target and candidate both display Dick Service but have different certificate/public-key fingerprints; valid self-signing and original-install update compatibility are separate claims.

---
