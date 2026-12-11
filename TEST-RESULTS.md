# Verification

Run against PostgreSQL 17.12, Elixir 1.19.5 / OTP 27 and Node 24.22.3.

- AshTypescript code generation check and strict TypeScript compilation passed.
- The generated client ran against the real local RPC route and a live Oban queue.
  It isolated drafts, changed an explicit selection before submission, rejected
  another owner/tenant, blocked edits and repeats after submission, deleted exactly
  two composite-key records, and paged through successful results whose titles
  were still available after deletion.
- The direct Ash checks covered loaded Elixir structs, named composite identities,
  deduplication, malformed references, the private outcome action, and permission
  revocation before execution.
- The worker regression suite passed actual update and destroy, rollback, atomic
  enqueue, wrong actor/tenant, empty batch, and concurrent execution fencing.
- After deliberately halting the worker VM and restarting PostgreSQL, the
  pre-execution claim ran once, the potentially committed item stayed unknown
  without replay, and stale tokens could not change its outcome.
- Original storage verification passed, including migration and lease expiry.

This does not claim production hardening, throughput benchmarks, or exactly-once
effects in external systems. See README for setup and reproducible commands.
