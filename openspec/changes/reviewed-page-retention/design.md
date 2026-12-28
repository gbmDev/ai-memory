## Decision

The new route advertises a versioned capability through admin status. It computes one sorted plan from the provider's current scope, returns counts and an opaque digest, and re-plans before any apply. A stale digest stops before all writes. Each eviction uses the existing latest-ID conditional Wiki operation. Concurrent changes after the plan check may yield a partial result; the endpoint never substitutes a new candidate mid-run.

The initial reviewed contract handles cold-page eviction. TTL deletion and tombstone cleanup can purge historical chains. Raw observation pruning, ledger cleanup, and cold compaction also need independent exact-target binding before a reviewed apply can include them. The route reports unavailable apply when those passes are enabled or have matching work, preserving the original sweep's behavior. It does not represent scope-level transactional rollback.
