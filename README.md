# TrendGuard

A gold trading bot for Exness that trades **practice money only**. The Windows app refuses real accounts. On a server with the web app, you can choose a real one: see below.

**Download:** [TrendGuard.exe](https://github.com/tusshr/trendguard/releases/latest) (Windows 10 or 11). Open it, type in an Exness demo account (Standard, MT5, USD, balance 50000), and press Start. It installs its own MetaTrader 5 and updates itself.

**Do not expect profit.** In MetaTrader's Strategy Tester on Exness prices it lost money from mid 2017 to 2022 and made money from 2023 to 2026, mostly because gold itself rose. The average trade cannot be told apart from zero.

## Rules
Buys when EMA 9 crosses above EMA 21 on a closed 1-hour candle. Sells when it crosses back, or at a stop 3 x ATR(14) below entry. Risks 0.25% per trade, stops for the day at a 2% loss and stops fully 10% below its peak.

## Files
| Folder | What |
|---|---|
| `bot/` | The MetaTrader 5 bot (MQL5) and its checks |
| `app/` | The Windows app (C#). `build.sh` builds it, `release.sh` signs and publishes an update |
| `run/` | Runs the bot on a Linux server, alone or with the web app |
| `research/` | The backtests |

## On a server
Needs Docker, about 1 GB of free memory and 4 GB of disk, on an x86 machine. With `TG_REMOTE=1` the bot stops following the gold trend and trades what the web app orders. It still checks every order itself: loss, spread, margin, daily and total limit.

1. Install MetaTrader 5 from Exness in a Wine folder and put that folder in `run/prefix/`.
2. `docker build -t trendguard-bot -f run/Dockerfile .`, and build the web app as `trendguard-web`.
3. Put the settings that `run/compose.yaml` asks for in `run/.env`, then `docker compose -f run/compose.yaml up -d`.

The web app can change the account later, in Settings. It then wins over the one in `run/.env`.

**Real money.** With `TG_REMOTE=1` the bot also trades a real account, if you choose one. No rule here is proven to make a profit, and you can lose what you put in. Try it on a demo account first.

One set of containers trades one account. For another account, use another `.env` file and project name.
