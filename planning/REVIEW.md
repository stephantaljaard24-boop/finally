# Plan Review

## Findings

1. `OPENROUTER_API_KEY` is marked as required, but the plan also says `LLM_MOCK=true` should allow development and CI without calling OpenRouter. Those two requirements conflict unless startup and chat handling explicitly degrade when the key is missing and mock mode is enabled. See `planning/PLAN.md:123-132` and `planning/PLAN.md:324-329`.

2. The database persistence story is inconsistent. The directory structure says top-level `db/` is the runtime mount point, but the example `podman run` command uses a named volume mounted at `/app/db`, which does not map to the repository `db/` directory on the host. The plan needs one clear model for persistence so implementation and scripts do not diverge. See `planning/PLAN.md:101-102`, `planning/PLAN.md:114-115`, and `planning/PLAN.md:382-389`.

3. The watchlist UI requires a "daily change %" column, but the market-data contract only guarantees current price, previous price, and timestamp on SSE events. That is not enough to define a true daily percentage change without an explicit prior-close or session-open reference. As written, implementers will likely end up showing change since page load instead of daily change. See `planning/PLAN.md:25`, `planning/PLAN.md:152`, and `planning/PLAN.md:339`.

4. Storing cash, prices, and quantities as SQLite `REAL` values is risky given the plan also supports fractional shares and delete-on-zero position cleanup. Repeated buy/sell cycles can leave tiny residuals that break equality checks or prevent a position from ever reaching an exact zero. The plan should specify decimal-safe handling or integer minor units. See `planning/PLAN.md:171-173` and `planning/PLAN.md:191-199`.

## Summary

The architecture is coherent overall, but the plan still needs tighter contracts around auth-less/mock LLM startup, database volume semantics, time-series metadata for the watchlist UI, and numeric precision.
