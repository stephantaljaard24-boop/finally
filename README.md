# FinAlly — AI Trading Workstation

A visually stunning AI-powered trading workstation that streams live market data, simulates portfolio trading, and integrates an LLM chat assistant that can analyze positions and execute trades via natural language.

Built entirely by coding agents as a capstone project for an agentic AI coding course.

## Features

- **Live price streaming** via SSE with green/red flash animations
- **Simulated portfolio** — $10k virtual cash, market orders, instant fills
- **Portfolio visualizations** — heatmap (treemap), P&L chart, positions table
- **AI chat assistant** — analyzes holdings, suggests and auto-executes trades
- **Watchlist management** — track tickers manually or via AI
- **Dark terminal aesthetic** — Bloomberg-inspired, data-dense layout

## Architecture

Single container (Podman) serving everything on port 8000:

- **Frontend**: Next.js (static export) with TypeScript and Tailwind CSS
- **Backend**: FastAPI (Python/uv) with SSE streaming
- **Database**: SQLite with lazy initialization
- **AI**: LiteLLM → OpenRouter (Cerebras inference) with structured outputs
- **Market data**: Built-in GBM simulator (default) or Massive API (optional)

## Quick Start

The project ships with Podman as the primary container engine.

### Using the start/stop scripts (recommended)

```bash
# Clone and configure
cp .env.example .env
# Add your OPENROUTER_API_KEY to .env

# macOS / Linux
scripts/start_mac.sh      # build (first run) + start; add --build to force a rebuild
scripts/stop_mac.sh       # stop and remove the container (data in ./db persists)
```

```powershell
# Windows (PowerShell)
scripts\start_windows.ps1  # build (first run) + start; add --build to force a rebuild
scripts\stop_windows.ps1   # stop and remove the container (data in ./db persists)
```

Then open http://localhost:8000

### Manual Podman commands

```bash
podman build -t finally .
podman run -d --name finally -v "$(pwd)/db:/app/db" -p 8000:8000 --env-file .env finally

# Open http://localhost:8000
```

The SQLite database is written to `./db/finally.db` on the host via a bind mount, so it
persists across container restarts and is inspectable directly.

> The Docker CLI is drop-in compatible: swap `podman` for `docker` in any command above,
> or use `docker compose up` / `podman compose up` with the optional `docker-compose.yml`.

## Environment Variables

| Variable | Required | Description |
|---|---|---|
| `OPENROUTER_API_KEY` | Only if `LLM_MOCK` ≠ `true` | OpenRouter API key for AI chat; not needed in mock mode |
| `MASSIVE_API_KEY` | No | Massive (Polygon.io) key for real market data; omit to use simulator |
| `LLM_MOCK` | No | Set `true` for deterministic mock LLM responses (testing) |

## Project Structure

```
finally/
├── frontend/    # Next.js static export
├── backend/     # FastAPI uv project
├── planning/    # Project documentation and agent contracts
├── test/        # Playwright E2E tests
├── db/          # SQLite volume mount (runtime)
└── scripts/     # Start/stop helpers
```

## License

See [LICENSE](LICENSE).
