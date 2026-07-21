# Market Data Interface — Design

How FinAlly retrieves stock prices from either the Massive API or an
in-process simulator behind a single, source-agnostic interface, per
`PLAN.md` §6. Built on the research in `MASSIVE_API.md`.

## Goals

- Downstream code (SSE stream, portfolio valuation, trade execution) never
  knows or cares whether prices come from a real API or a simulator.
- Switching source is a single environment variable (`MASSIVE_API_KEY`) —
  no code change, no restart-time flag.
- Both implementations converge on the same shared, thread-safe cache so
  reads are always synchronous and non-blocking, regardless of how the
  underlying source fetches data (async simulator loop vs. blocking REST
  polling in a thread).

## Architecture

```
MarketDataSource (ABC)
├── SimulatorDataSource   → GBMSimulator, in-process, no external dependency
└── MassiveDataSource     → Massive REST snapshot polling (massive-com/client-python)
        │
        ▼
   PriceCache (thread-safe, in-memory, single instance)
        │
        ├──→ SSE endpoint  GET /api/stream/prices
        ├──→ Portfolio valuation (unrealized P&L, total value)
        └──→ Trade execution (fill price for market orders)
```

`create_market_data_source(cache)` is a factory that reads
`MASSIVE_API_KEY` from the environment and returns the appropriate,
*unstarted* implementation:

```python
def create_market_data_source(price_cache: PriceCache) -> MarketDataSource:
    api_key = os.environ.get("MASSIVE_API_KEY", "").strip()
    if api_key:
        return MassiveDataSource(api_key=api_key, price_cache=price_cache)
    return SimulatorDataSource(price_cache=price_cache)
```

## The `MarketDataSource` contract

```python
class MarketDataSource(ABC):
    @abstractmethod
    async def start(self, tickers: list[str]) -> None: ...

    @abstractmethod
    async def stop(self) -> None: ...

    @abstractmethod
    async def add_ticker(self, ticker: str) -> None: ...

    @abstractmethod
    async def remove_ticker(self, ticker: str) -> None: ...

    @abstractmethod
    def get_tickers(self) -> list[str]: ...
```

Lifecycle:

```python
cache = PriceCache()
source = create_market_data_source(cache)
await source.start(["AAPL", "GOOGL", ...])   # backend startup
...
await source.add_ticker("TSLA")               # user adds to watchlist via chat/UI
await source.remove_ticker("GOOGL")
...
await source.stop()                            # backend shutdown
```

`start()` is called exactly once and must leave the cache populated
immediately — SSE clients connecting right after startup should not see an
empty watchlist while waiting for the first tick/poll.

## Shared data model

```python
@dataclass(frozen=True, slots=True)
class PriceUpdate:
    ticker: str
    price: float
    previous_price: float
    timestamp: float  # Unix seconds

    @property
    def change(self) -> float: ...
    @property
    def change_percent(self) -> float: ...
    @property
    def direction(self) -> str: ...  # "up" | "down" | "flat"
    def to_dict(self) -> dict: ...
```

Both sources produce exactly this shape regardless of what the underlying
data looked like (GBM float vs. Massive's `lastTrade.p`). `PriceCache`
computes `previous_price`/`direction` itself from the last stored value, so
neither source needs to track deltas — it just reports the current price.

```python
class PriceCache:
    def update(self, ticker: str, price: float, timestamp: float | None = None) -> PriceUpdate: ...
    def get(self, ticker: str) -> PriceUpdate | None: ...
    def get_all(self) -> dict[str, PriceUpdate]: ...
    def get_price(self, ticker: str) -> float | None: ...
    def remove(self, ticker: str) -> None: ...
    @property
    def version(self) -> int: ...  # bumped on every update, for SSE diffing
```

A monotonic `version` counter lets the SSE loop cheaply detect "did anything
change since I last looked" without deep-comparing dictionaries.

## `MassiveDataSource` — implementation notes

Polls the [Full Market Snapshot endpoint](MASSIVE_API.md#31-full-market-snapshot--batch-quote-for-the-whole-watchlist)
for the entire watchlist in one call per cycle:

```python
class MassiveDataSource(MarketDataSource):
    def __init__(self, api_key: str, price_cache: PriceCache, poll_interval: float = 15.0):
        ...

    async def start(self, tickers: list[str]) -> None:
        self._client = RESTClient(api_key=self._api_key)
        self._tickers = list(tickers)
        await self._poll_once()          # cache populated before start() returns
        self._task = asyncio.create_task(self._poll_loop())

    async def _poll_once(self) -> None:
        snapshots = await asyncio.to_thread(self._fetch_snapshots)  # sync client → thread
        for snap in snapshots:
            self._cache.update(
                ticker=snap.ticker,
                price=snap.last_trade.price,
                timestamp=snap.last_trade.sip_timestamp / 1_000_000_000,  # ns → s, see MASSIVE_API.md §6
            )

    def _fetch_snapshots(self) -> list:
        return self._client.get_snapshot_all(
            market_type=SnapshotMarketType.STOCKS,
            tickers=self._tickers,
        )
```

Key decisions, each traceable to a constraint from `MASSIVE_API.md`:

- **One call per poll cycle, not one per ticker** — the snapshot endpoint
  accepts a ticker list, so watchlist growth doesn't cost more API calls.
  This is what makes the free/Starter 5-calls/min tier viable at all.
- **`asyncio.to_thread()`** — `massive.RESTClient` is synchronous; calling it
  directly on the event loop would stall SSE delivery to every connected
  client for the duration of the HTTP round-trip.
- **`poll_interval` defaults to 15s** — matches the Starter-tier budget (5
  calls/min = 1 call per 12s minimum; 15s leaves headroom). Configurable so a
  Developer/Advanced-tier key can poll faster.
- **Use `last_trade.sip_timestamp`, not `.timestamp`** — the Python client's
  `LastTrade` model has no generic `.timestamp` attribute; it exposes
  `sip_timestamp`/`participant_timestamp`/`trf_timestamp` instead, all
  nanosecond epoch. Divide by `1_000_000_000`, not `1_000` (see
  `MASSIVE_API.md` §6). Aggregate endpoints (`day`, `prevDay`) use
  millisecond timestamps instead; don't reuse the same field name or
  conversion constant across both without checking which one it came from.
- **Failures don't crash the loop** — a failed poll (401 bad key, 429 rate
  limit, transient network error) logs and waits for the next cycle rather
  than propagating. Prices simply go stale by one interval rather than the
  whole watchlist dying.
- **`add_ticker`/`remove_ticker` are cheap** — they mutate the in-memory
  ticker list; the change takes effect on the *next* poll cycle rather than
  triggering an immediate extra API call (which would blow the rate budget
  if a user added several tickers in quick succession via chat).

## `SimulatorDataSource` — implementation notes

See `MARKET_SIMULATOR.md` for the GBM math. From the interface's point of
view it's symmetric with `MassiveDataSource`: same `start`/`stop`/
`add_ticker`/`remove_ticker`/`get_tickers` contract, same `PriceCache.update()`
calls, just driven by an in-process `asyncio` loop stepping a model instead
of an HTTP poll running in a thread.

## Why REST polling, not WebSocket

Massive offers a WebSocket feed (`MASSIVE_API.md` §5) that would push
per-trade updates without polling. It was deliberately not used:

| | REST polling | WebSocket |
|---|---|---|
| Works on free/Starter tier | Yes | No (real-time WS requires Advanced+) |
| Connection lifecycle | Stateless HTTP call | Persistent connection, reconnect/backoff logic needed |
| Matches simulator's model | Yes — simulator already runs a periodic tick loop; polling mirrors that shape | No — would need a different code path from the simulator |
| Update cadence needed | ~500ms–15s is plenty for a watchlist UI | Sub-second, more than needed |

Polling keeps both implementations structurally similar (periodic write to
`PriceCache`) and keeps the Massive path usable by students on the free tier,
which matters more for this course project than shaving polling latency.

## Why a shared `PriceCache` instead of each source pushing to SSE directly

- **Decoupling**: SSE, portfolio valuation, and trade execution all need
  "current price," and none of them should know whether that price came from
  a 500ms simulator tick or a 15s API poll.
- **Multiple readers, one writer**: many SSE clients (browser tabs) can read
  the same cache without each triggering its own upstream fetch.
- **Forward-compatible with multi-user**: swapping the data source or adding
  a second consumer doesn't touch the cache's contract.

## Testing implications

Because both sources satisfy the same ABC, tests can run the full
SSE/portfolio/trade-execution stack against `SimulatorDataSource` (fast,
deterministic-enough, no API key) and only unit-test `MassiveDataSource` in
isolation with the Massive client mocked — no live API key is needed in CI.
`LLM_MOCK`-style determinism isn't needed here since prices are expected to
move; tests assert on cache *behavior* (updates arrive, `add_ticker`/
`remove_ticker` work, version increments) rather than exact price values.
