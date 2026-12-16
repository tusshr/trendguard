# TrendGuard

A gold trading bot for Exness that trades **practice money only**. It refuses real accounts.

**Download:** [TrendGuard.exe](https://github.com/tusshr/trendguard/releases/latest) (Windows 10 or 11). Open it, type in an Exness demo account (Standard, MT5, USD, balance 50000), and press Start. It installs its own MetaTrader 5 and updates itself.

**Do not expect profit.** In MetaTrader's Strategy Tester on Exness prices it lost money from mid 2017 to 2022 and made money from 2023 to 2026, mostly because gold itself rose. The average trade cannot be told apart from zero.

## Rules
Buys when EMA 9 crosses above EMA 21 on a closed 1-hour candle. Sells when it crosses back, or at a stop 3 x ATR(14) below entry. Risks 0.25% per trade, stops for the day at a 2% loss and stops fully 10% below its peak.

## Files
| Folder | What |
|---|---|
| `bot/` | The MetaTrader 5 bot (MQL5) and its checks |
| `app/` | The Windows app (C#). `build.sh` builds it, `release.sh` signs and publishes an update |
| `run/` | Runs the bot on Linux in a container. Set `TG_LOGIN` and `TG_SERVER`, and put the password in `~/demo.pw` |
| `research/` | The backtests |
