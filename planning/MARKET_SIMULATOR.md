# Market Simulator — Design

The default `MarketDataSource` implementation (used whenever `MASSIVE_API_KEY`
is unset — see `MARKET_INTERFACE.md`), generating realistic, correlated,
live-updating stock prices with no external dependency. This is what most
users of the project actually run, since a Massive API key is optional.

## Goals

- Prices should *look* real: continuous small moves most of the time, the
  occasional sharp jump, related stocks drifting together.
- No external calls, no API key, no rate limits — starts instantly, runs
  forever, deterministic in shape even if not in exact value.
- Same `MarketDataSource` contract as `MassiveDataSource`, so nothing
  downstream needs to know which one is running.

## The model: Geometric Brownian Motion (GBM)

GBM is the standard stochastic model for stock prices — the same process
underlying Black-Scholes. Over a small time step `dt`:

```
S(t+dt) = S(t) * exp((μ − σ²/2)·dt + σ·√dt·Z)
```

- `S(t)` — current price
- `μ` (mu) — annualized drift (expected return)
- `σ` (sigma) — annualized volatility
- `dt` — time step, expressed as a fraction of a trading year
- `Z` — a standard normal random draw (this tick's random shock)

The `− σ²/2` term is the Itô correction — without it, the *expected* price
under repeated compounding would drift upward even with `μ = 0`, because
`exp` of a symmetric random variable is not symmetric.

### Choosing `dt`

Ticks happen every 500ms. Expressed as a fraction of a trading year:

```python
TRADING_SECONDS_PER_YEAR = 252 * 6.5 * 3600   # 5,896,800 (252 days × 6.5h × 3600s)
DEFAULT_DT = 0.5 / TRADING_SECONDS_PER_YEAR    # ≈ 8.48e-8
```

At this `dt`, a stock with `σ = 0.25` moves roughly `σ·√dt ≈ 0.00075%` per
tick — sub-cent on a $100 stock, which is what makes the tick-by-tick series
look continuous rather than jumpy, while still compounding to realistic
daily/annual volatility over thousands of ticks.

## Correlated moves across tickers

Real stocks don't move independently — tech names tend to rise and fall
together, sector peers more so. Naively drawing an independent `Z` per
ticker per tick would miss this entirely, so correlation is injected via
Cholesky decomposition:

1. Build an `n×n` correlation matrix from sector groupings (below).
2. Compute its Cholesky factor `L` (`L·Lᵀ = correlation matrix`).
3. Each tick, draw `n` independent standard normals `Z_independent`.
4. `Z_correlated = L @ Z_independent` — now the draws have the target
   pairwise correlation structure while each individual `Z_correlated[i]`
   is still marginally standard normal (so the GBM formula above still
   applies per-ticker, just with correlated inputs).

```python
def _rebuild_cholesky(self) -> None:
    n = len(self._tickers)
    if n <= 1:
        self._cholesky = None
        return
    corr = np.eye(n)
    for i in range(n):
        for j in range(i + 1, n):
            rho = self._pairwise_correlation(self._tickers[i], self._tickers[j])
            corr[i, j] = corr[j, i] = rho
    self._cholesky = np.linalg.cholesky(corr)
```

Rebuilt whenever a ticker is added/removed (O(n²), fine — watchlists here
are tens of tickers, not thousands).

### Correlation groups (seed data)

| Group | Tickers | Intra-group ρ |
|---|---|---|
| Tech | AAPL, GOOGL, MSFT, AMZN, META, NVDA, NFLX | 0.6 |
| Finance | JPM, V | 0.5 |
| TSLA | (itself) | 0.3 with everything — "does its own thing" |
| Cross-group / unknown | any pair not above | 0.3 |

Tickers added dynamically (e.g. via chat, not in the seed table) get
`DEFAULT_PARAMS = {sigma: 0.25, mu: 0.05}` and the cross-group correlation of
0.3 — plausible middle-of-the-road behavior without needing per-ticker
tuning for every symbol a user might type.

## Per-ticker parameters

Seed prices and `(μ, σ)` are chosen to be recognizable and to produce
visually distinct behavior across the default watchlist:

```python
SEED_PRICES = {"AAPL": 190.00, "GOOGL": 175.00, "MSFT": 420.00, "AMZN": 185.00,
                "TSLA": 250.00, "NVDA": 800.00, "META": 500.00, "JPM": 195.00,
                "V": 280.00, "NFLX": 600.00}

TICKER_PARAMS = {
    "AAPL":  {"sigma": 0.22, "mu": 0.05},
    "NVDA":  {"sigma": 0.40, "mu": 0.08},  # high vol, strong drift
    "TSLA":  {"sigma": 0.50, "mu": 0.03},  # highest vol
    "JPM":   {"sigma": 0.18, "mu": 0.04},  # low vol (bank)
    "V":     {"sigma": 0.17, "mu": 0.04},  # low vol (payments)
    ...
}
```

Volatility ranking roughly mirrors real-world reputations (TSLA/NVDA loud,
JPM/V quiet) so the simulated watchlist "feels" plausible to anyone who
recognizes the tickers, without claiming actual calibration to real market
statistics.

## Random shock events

Pure GBM looks smooth and a little boring for a live demo. A small
independent chance per ticker per tick injects a sudden 2–5% jump:

```python
if random.random() < self._event_prob:      # default 0.001 (0.1%)
    shock_magnitude = random.uniform(0.02, 0.05)
    shock_sign = random.choice([-1, 1])
    self._prices[ticker] *= 1 + shock_magnitude * shock_sign
```

With `event_probability = 0.001`, 10 tickers, and 2 ticks/sec, expect an
event roughly every 50 seconds across the whole watchlist — frequent enough
to be noticeable on a live screen, rare enough to still read as an "event"
rather than noise. This is a deliberate presentation choice, not a
statistically calibrated jump-diffusion model (no attempt to match, e.g.,
Merton jump-diffusion parameter estimates from real data).

## Code structure

```
GBMSimulator            — pure model: step(), add_ticker(), remove_ticker(),
                           get_price(), get_tickers(). No I/O, no async,
                           easy to unit test deterministically by seeding
                           numpy's RNG.

SimulatorDataSource      — MarketDataSource adapter: owns a GBMSimulator +
                           an asyncio task that calls step() every
                           update_interval seconds and writes results into
                           the shared PriceCache.
```

Splitting the math (`GBMSimulator`) from the async/cache plumbing
(`SimulatorDataSource`) means the model itself can be tested with plain
`pytest` — no event loop, no cache, just "seed the RNG, call `step()` N
times, assert on the resulting price distribution's mean/variance."

```python
class GBMSimulator:
    def step(self) -> dict[str, float]:
        """Advance all tickers by one time step. Hot path — called every 500ms."""
        z_independent = np.random.standard_normal(len(self._tickers))
        z_correlated = self._cholesky @ z_independent if self._cholesky is not None else z_independent
        result = {}
        for i, ticker in enumerate(self._tickers):
            mu, sigma = self._params[ticker]["mu"], self._params[ticker]["sigma"]
            drift = (mu - 0.5 * sigma**2) * self._dt
            diffusion = sigma * math.sqrt(self._dt) * z_correlated[i]
            self._prices[ticker] *= math.exp(drift + diffusion)
            if random.random() < self._event_prob:
                ...  # shock, see above
            result[ticker] = round(self._prices[ticker], 2)
        return result


class SimulatorDataSource(MarketDataSource):
    async def start(self, tickers: list[str]) -> None:
        self._sim = GBMSimulator(tickers=tickers, event_probability=self._event_prob)
        for ticker in tickers:                       # seed cache before returning —
            self._cache.update(ticker, self._sim.get_price(ticker))  # SSE has data immediately
        self._task = asyncio.create_task(self._run_loop())

    async def _run_loop(self) -> None:
        while True:
            prices = self._sim.step()
            for ticker, price in prices.items():
                self._cache.update(ticker=ticker, price=price)
            await asyncio.sleep(self._interval)
```

`add_ticker`/`remove_ticker` on `SimulatorDataSource` delegate to the
underlying `GBMSimulator` (which rebuilds the Cholesky matrix) and
immediately seed/clear the cache entry, so a ticker added via chat shows a
price on the very next SSE push rather than waiting a full tick cycle.

## Testing approach

- **Model correctness**: seed `numpy`'s RNG, call `step()` many times,
  assert the empirical mean/variance of log-returns is consistent with the
  configured `μ`/`σ` within tolerance; assert pairwise correlation between
  two tech tickers is higher than between a tech and a finance ticker.
- **Adapter behavior**: `SimulatorDataSource.start()` populates the cache
  before returning; `add_ticker`/`remove_ticker` update both the simulator
  and the cache; `stop()` cancels the background task cleanly.
- No snapshot/golden-value tests on exact prices — the model is
  intentionally stochastic; tests assert on statistical properties and
  interface behavior, not specific numbers.

## Non-goals

- Not a calibrated financial model — parameters are chosen for visual
  plausibility on a demo/trading-terminal UI, not to match real historical
  volatility or drift estimates.
- No order book, no bid/ask spread, no volume simulation — `PLAN.md`
  restricts the whole project to market orders filled at a single "current
  price," so the simulator only needs to produce that one number per ticker.
- No market-hours gating (pre-market/after-hours/weekends) — the simulator
  runs continuously regardless of wall-clock time, which is desirable for a
  course project that should show live-updating prices whenever it's
  demoed, not just during NYSE hours.
