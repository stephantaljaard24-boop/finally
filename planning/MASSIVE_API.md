# Massive API (formerly Polygon.io) — Research Notes

Research reference for FinAlly's real-market-data integration. Massive is the
rebrand of Polygon.io (rebranded 2025-10-30); legacy Polygon.io API keys and
the `massive` PyPI package continue to work. This document covers only the
REST surface needed to fetch real-time-ish and end-of-day prices for a
watchlist of tickers — not options, forex, crypto, or fundamentals.

Sources are linked at the bottom of each section.

---

## 1. Account & Access

- Base host: `https://api.massive.com` (legacy `https://api.polygon.io` also
  routes correctly).
- Auth: API key passed as a query param (`?apiKey=...`) or Bearer header when
  hitting REST directly; the Python client takes it as a constructor arg.
- Get a key from the Massive dashboard. `.env` in this project stores it as
  `MASSIVE_API_KEY`.

### Pricing tiers (Stocks API)

| Plan | Price | Data recency | Notes |
|---|---|---|---|
| Stocks Basic | Free | 15-min delayed, end-of-day aggregates only | **5 API calls/minute** limit |
| Stocks Starter | $29/mo | 15-min delayed | Adds snapshots |
| Stocks Developer | $79/mo | 15-min delayed | Higher limits, more history |
| Stocks Advanced | $199/mo | Real-time | Unlimited calls |
| Stocks Business | Custom | Real-time | SLA, fair market value fields |

The free tier's **5 calls/min** ceiling is the binding constraint for this
project — it's why polling (not per-tick WebSocket) at a coarse interval is
the only viable approach without a paid plan. [Request limit FAQ](https://massive.com/knowledge-base/article/what-is-the-request-limit-for-massives-restful-apis) · [Pricing](https://massive.com/pricing)

---

## 2. Python Client

```bash
uv add massive   # or: pip install -U massive   (requires Python 3.9+)
```

```python
from massive import RESTClient

client = RESTClient(api_key="YOUR_KEY")
```

Debugging: `RESTClient(api_key=..., trace=True, verbose=True)` logs outgoing
requests. The client is **synchronous** — in an asyncio app it must be called
via `asyncio.to_thread(...)` to avoid blocking the event loop.

[Python client repo](https://github.com/massive-com/client-python)

---

## 3. Endpoints relevant to FinAlly

FinAlly needs two things: (a) a live-ish price per watchlist ticker on a
recurring poll, and (b) end-of-day/historical bars for charting. Massive's
**snapshot** endpoints cover (a); **aggregates** cover (b).

### 3.1 Full Market Snapshot — batch quote for the whole watchlist

The single most important endpoint for this project: one call returns the
latest trade, quote, minute bar, and previous-day bar for *every* ticker
requested, in one response. This is what polling should hit — one request
per cycle instead of one per ticker.

```
GET /v2/snapshot/locale/us/markets/stocks/tickers?tickers=AAPL,MSFT,GOOGL
```

Query params:
- `tickers` (comma-separated, case-sensitive) — omit to get the entire market (10,000+ symbols; not needed here)
- `include_otc` (bool, default `false`)

Response shape (per ticker):
```json
{
  "ticker": "AAPL",
  "todaysChange": 0.98,
  "todaysChangePerc": 0.82,
  "updated": 1605195918306274000,
  "day":     { "o": 119.62, "h": 120.53, "l": 118.81, "c": 120.42, "v": 28727868, "vw": 119.725 },
  "min":     { "o": 120.435, "h": 120.468, "l": 120.37, "c": 120.4201, "v": 270796 },
  "prevDay": { "o": 117.19, "h": 119.63, "l": 116.44, "c": 119.49, "v": 110597265 },
  "lastTrade": { "p": 120.47, "s": 236, "t": 1605195918306274000, "x": 10 },
  "lastQuote": { "p": 120.46, "P": 120.47, "t": 1605195918507251700 }
}
```

Python client (this is the call FinAlly's `MassiveDataSource` uses):

```python
from massive.rest.models import SnapshotMarketType

snapshots = client.get_snapshot_all(
    market_type=SnapshotMarketType.STOCKS,
    tickers=["AAPL", "MSFT", "GOOGL"],
)
for snap in snapshots:
    print(snap.ticker, snap.last_trade.price, snap.last_trade.sip_timestamp)
```

Access: Starter plan and above. Free "Basic" tier does **not** include
snapshots — see §4 fallback. [Docs](https://massive.com/docs/rest/stocks/snapshots/full-market-snapshot)

### 3.2 Single Ticker Snapshot

Same payload shape as above, scoped to one symbol. Rarely useful here since
the full-market call already batches the whole watchlist in one request —
using this per-ticker would burn through the free-tier rate limit far faster.

```
GET /v2/snapshot/locale/us/markets/stocks/tickers/{ticker}
```

[Docs](https://massive.com/docs/rest/stocks/snapshots/single-ticker-snapshot)

### 3.3 Previous Day Bar — end-of-day close

Cheapest way to get a clean EOD OHLC for a ticker (available even on the free
Basic tier, since it's an aggregate, not a snapshot):

```
GET /v2/aggs/ticker/AAPL/prev
```

```python
prev = client.get_previous_close_agg(ticker="AAPL")
```

Response: single-element `results[]` array with `o/h/l/c/v/vw/t/n`.
[Docs](https://massive.com/docs/rest/stocks/aggregates/previous-day-bar)

### 3.4 Custom Bars (Aggregates) — historical range for charts

For the main chart's price history (and for backfilling a sparkline on first
load, if desired):

```
GET /v2/aggs/ticker/{ticker}/range/{multiplier}/{timespan}/{from}/{to}
```

`timespan` ∈ `minute|hour|day|week|month|quarter|year`. `from`/`to` accept
`YYYY-MM-DD` or millisecond epoch. `limit` caps at 50,000 rows (default 5,000).

```python
aggs = list(client.list_aggs(
    ticker="AAPL", multiplier=1, timespan="day",
    from_="2026-01-01", to="2026-07-14", limit=5000,
))
```

Included on all plans; historical depth (2–10 years vs. full history since
2003-09-10) scales with plan tier. [Docs](https://massive.com/docs/rest/stocks/aggregates/custom-bars)

---

## 4. Rate limits in practice

With the free **Basic** tier (5 calls/min, no snapshot access), a full-market
snapshot poll isn't available at all — the project would need to fall back to
`get_previous_close_agg` per ticker, which is only EOD data anyway and not
useful for a "live" watchlist. In practice, this project targets the
**Starter** tier or above for the snapshot endpoint, and paces polling to
stay under the plan's call budget:

| Plan | Calls/min | Safe poll interval for a ~10-ticker watchlist (1 call/cycle) |
|---|---|---|
| Basic (free) | 5 | N/A — no snapshot access |
| Starter | 5 | 15s |
| Developer | 100 | 2–5s |
| Advanced/Business | unlimited | as fast as needed (real-time) |

Because the Full Market Snapshot endpoint accepts a comma-separated ticker
list, watchlist size doesn't change the call count — it's always **one call
per poll cycle**, regardless of 1 ticker or 50.

---

## 5. WebSocket (considered, not used)

Massive also offers a WebSocket feed (`wss://socket.massive.com/stocks`,
legacy `wss://socket.polygon.io/stocks`) with per-trade (`T.`), per-quote
(`Q.`), and per-second/minute aggregate (`A.`/`AM.`) channels:

```python
from massive import WebSocketClient
ws = WebSocketClient(api_key="KEY", subscriptions=["T.AAPL", "T.MSFT"])
ws.run(handle_msg=lambda msgs: [print(m) for m in msgs])
```

**Not used in this project** — REST polling was chosen deliberately (see
`MARKET_INTERFACE.md` §"Why REST polling, not WebSocket") because it works
uniformly across all plan tiers including free, needs no persistent
connection management/reconnect logic in the backend, and the watchlist is
small enough that 2–15s polling is visually indistinguishable from streaming.
[WebSocket docs](https://massive.com/docs/websocket/stocks/overview)

---

## 6. Gotchas discovered during research

- **Timestamp units differ by endpoint.** `lastTrade.t` and `lastQuote.t` in
  the raw JSON response are **nanosecond** Unix epoch (SIP timestamps) — a
  19-digit number. Aggregate bars (`day`, `min`, `prevDay`, and `/range`/
  `/prev` results) use **millisecond** epoch — a 13-digit number. Dividing a
  nanosecond value by 1000 yields microseconds, not seconds; it must be
  divided by `1_000_000_000`. This is easy to get wrong when copying
  aggregate-timestamp handling to trade-timestamp handling.
- **The Python client's `LastTrade` model has no `.timestamp` attribute.**
  The raw JSON key `t` gets parsed into three separate fields instead:
  `sip_timestamp`, `participant_timestamp`, `trf_timestamp` (all nanosecond
  epoch; `sip_timestamp` is the one to use as "when the trade was recorded").
  Code written against `snap.last_trade.timestamp` (a name that *sounds*
  right and matches the aggregate-bar convention) raises `AttributeError` at
  runtime against `massive` 2.x — verified against the pinned `massive==2.2.0`
  source. If that error is swallowed by a broad `except AttributeError`
  around per-snapshot processing, every snapshot silently fails to update
  and the bug produces no visible symptom beyond stale prices.
- **Snapshots require ≥ Starter plan.** The free Basic tier only exposes
  aggregates (EOD/previous close), not `lastTrade`/`lastQuote`/`day`/`min`.
  Design code so it degrades gracefully (or documents the requirement)
  rather than assuming every key has snapshot access.
- **Ticker casing is case-sensitive** in the `tickers` query param — send
  upper-case symbols.
- **`include_otc=false` by default** — fine for the default watchlist (all
  major exchange-listed names), but worth knowing if a user adds an OTC
  ticker via chat and it silently doesn't appear.
- **Synchronous client** — `massive.RESTClient` makes blocking HTTP calls;
  any use inside an `asyncio` app (this project's FastAPI backend) must go
  through `asyncio.to_thread()`.

---

## Sources

- [Stocks REST API overview](https://massive.com/docs/rest/stocks/overview)
- [Full Market Snapshot](https://massive.com/docs/rest/stocks/snapshots/full-market-snapshot)
- [Single Ticker Snapshot](https://massive.com/docs/rest/stocks/snapshots/single-ticker-snapshot)
- [Previous Day Bar](https://massive.com/docs/rest/stocks/aggregates/previous-day-bar)
- [Custom Bars (Aggregates)](https://massive.com/docs/rest/stocks/aggregates/custom-bars)
- [Python client (massive-com/client-python)](https://github.com/massive-com/client-python)
- [Request limit FAQ](https://massive.com/knowledge-base/article/what-is-the-request-limit-for-massives-restful-apis)
- [Timestamps FAQ](https://polygon.io/knowledge-base/categories/timestamps)
- [WebSocket overview](https://massive.com/docs/websocket/stocks/overview)
- [Pricing](https://massive.com/pricing)
