## Implementation

Integration baseline gbmDev/main 5d22708a1. Preserve the Windows helpers and
existing sweep. Reject confirmed eviction when token cleanup is active.
The follow-up installation request authorizes the 3.8.5 runtime and maintenance
adapter upgrade. Preserve the original checkout, configuration and hook paths.
Rollback after migration requires the matched cold database, wiki and executable.
Preserve any later writes separately before recovery.

- [x] Add exact plan computation and conditional eviction.
- [x] Expose scope-bound review and apply through an additive admin HTTP capability.
- [x] Verify plan drift, scope mismatch and protected pages on synthetic data.

## Local verification

Rust 1.99.1 on Windows passed five reviewed tests and 49 sweep tests
(two overlap). The new token retention test failed before the guard.
The pinned 1.95 toolchain failed launching the proc-macro2 build script.
Independent review found no major regression. No full workspace result.
The external history consumer passed 58 tests against its current policy.
Its version and executable checks require separate validation before rollout.
Review every new sweep pass against the preview contract on future syncs.

## Windows activation

- [x] Rehearse migration on a private copy. Verify source identities and content,
  SQLite quick check and foreign keys before changing the running server.
- [x] Verify binary and version together offline. Reject unsupported tool pruning
  and unknown watermark changes. Validate maintenance pins and all 61 tests.
- [x] Test successful and interrupted backup rotation with disposable storage.
- [x] Stop the old server via its dedicated console and verify a cold copy.
- [x] Confirm live identity, two scoped dry runs, and the final data comparison.

Deployment receipts and host-specific measurements stay with the operator.
