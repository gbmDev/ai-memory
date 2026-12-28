## Why

The retention dry run and execution are independent. A client confirming an earlier list cannot currently constrain the mutation.

## What Changes

- Add an opt-in admin route binding reviewed cold-page eviction to the current provider instance, project scope, and exact page versions.
- Preserve the existing sweep and its callers. Refuse the new apply route when the configured sweep includes passes without exact target binding.

## Impact

Admin HTTP, provider status, and a read-only planner with conditional wiki eviction. Verification uses disposable stores.
