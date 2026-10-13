This portable-spec fixture contains:

- `source-authority-v1.json`, the exact 274,410-byte authority document bound by the product lock.
- `sync/mutex.cr` and `sync/mu.cr`, copied byte-for-byte from Crystal 1.21.1 commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`; the source is `Apache-2.0 WITH Swift-exception`.
- `LICENSE`, copied from that Crystal source archive; retain it with both source fixtures.

The source fixture hashes are recorded by the focused spec. The test uses sparse live roots: it does not reproduce or certify the full Crystal source tree. The authority is decoded and lock-checked, while resolver checks cover only the live target-root facts and candidates visited by these cases.

Filesystem checks use ordinary path inspection and file opens. They are not an atomic filesystem snapshot and do not exclude a concurrent mutation between inspection and capture. Capture checks the opened bytes against the locked size and SHA-256, and revalidation checks the captured unit; this is a bounded guard, not a race-free filesystem transaction.
