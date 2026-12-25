// TrendGuard: long-only H1 trend follower for gold. On its own it trades DEMO ACCOUNTS ONLY, without an override.
// With InpRemote the web app decides when to trade (see Remote.mqh), and real accounts are allowed: the owner picks one there on purpose. Every other safety check still applies.
// Attach to one gold chart (any timeframe; signals always use H1). Run it on ONE machine per account.
#property version "2.00"
#property strict
#include <Trade/Trade.mqh>
#include "Core.mqh"

input double InpRiskPct      = 0.25;   // Planned loss per trade, % of equity (max 1)
input int    InpFast         = 9;      // Fast EMA
input int    InpSlow         = 21;     // Slow EMA
input int    InpAtr          = 14;     // ATR period
input double InpStopAtr      = 3.0;    // Stop distance in ATRs
input double InpDayLossPct   = 2.0;    // No new trades for the day after this loss, %
input double InpMaxDDPct     = 10.0;   // Close and halt after this fall from peak, %
input double InpMaxSpreadAtr = 0.10;   // Skip entry while spread is above this share of ATR
input double InpMaxLeverage  = 2.0;    // Position value cap, multiple of equity
input bool   InpPush         = true;   // Phone alerts (set MetaQuotes ID in the terminal)
input bool   InpRemote       = false;  // Follow the web app's orders instead of the gold trend

#define MAGIC 260115         // identifies this bot's trades; not an input, because changing it would orphan an open trade and clear a halt
#define ENTRY_WINDOW 600     // seconds after the bar's first price in which an entry is still valid
#define SETTLE       10000   // ms to let positions and history sync after (re)connecting
#define CONFIRM      3000    // ms a drawdown breach must last, so one bad account reading cannot halt the bot
#define STUCK        600000  // ms before an unexplained balance change raises an alert

enum SYNC { WAITING, OK_SYNC, UNEXPLAINED };

CTrade trade;
Guard  g;
int    hFast = INVALID_HANDLE, hSlow = INVALID_HANDLE, hAtr = INVALID_HANDLE, hLock = INVALID_HANDLE;
bool   ready = false, tester = false, stateBad = false, dirty = false;
string who = "", lastNote = "", pushQueue[];
double savedPeak = 0;
ulong  upSince = 0, nextExit = 0, nextFix = 0, lagSince = 0, nextScan = 0, breachSince = 0, nextSave = 0, nextPush = 0, nextCancel = 0, offSince = 0;
int    fixTries = 0, closingNow = 0; SYNC sync = WAITING;

ulong Now() { return tester ? (ulong)TimeCurrent() * 1000 : GetTickCount64(); }   // the tester must obey the same delays as live trading

#include "Remote.mqh"

//--- reporting ------------------------------------------------------------------------------------
string Clean(string s) { StringReplace(s, "\"", "'"); StringReplace(s, "\r", " "); StringReplace(s, "\n", " "); return s; }
void Journal(const string event, const string detail, const bool push = false)
  {
   Print(event, " ", detail);
   if(tester) return;
   MqlDateTime d; TimeToStruct(TimeCurrent(), d);
   int f = FileOpen(StringFormat("TrendGuard_%s_%d%02d.csv", who, d.year, d.mon), FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if(f != INVALID_HANDLE) { FileSeek(f, 0, SEEK_END); FileWriteString(f, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS) + "," + _Symbol + "," + event + ",\"" + Clean(detail) + "\"\r\n"); FileClose(f); }
   int n = ArraySize(pushQueue);
   if(push && InpPush && n < 30) { ArrayResize(pushQueue, n + 1); pushQueue[n] = StringSubstr("TrendGuard " + _Symbol + " " + event + ": " + detail, 0, 250); }
  }
void Note(const string s, const bool push = false) { if(s != lastNote) { lastNote = s; Journal("STATUS", s, push); } }  // once per change, not per tick
void SendPush()   // the terminal allows 10 a minute; one per 7 s stays inside that without dropping any
  {
   if(ArraySize(pushQueue) == 0 || Now() < nextPush) return; nextPush = Now() + 7000;
   if(!TerminalInfoInteger(TERMINAL_NOTIFICATIONS_ENABLED) || SendNotification(pushQueue[0])) ArrayRemove(pushQueue, 0, 1);
  }

//--- state ----------------------------------------------------------------------------------------
string Scope() { return InpRemote ? "account" : _Symbol; }      // the web app may change the market: limits then belong to the whole account
string StateFile() { return StringFormat("TrendGuard_%s_%s_%I64d.state", who, Scope(), (long)MAGIC); }
bool Save()
  {
   if(tester) return true;
   if(stateBad) return false;                                    // never replace evidence of a damaged file
   dirty = true; string tmp = StateFile() + ".tmp", s = g.Pack();
   int f = FileOpen(tmp, FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON); if(f == INVALID_HANDLE) return false;
   FileWriteString(f, s); FileFlush(f); FileClose(f);
   f = FileOpen(tmp, FILE_READ | FILE_TXT | FILE_ANSI | FILE_COMMON); string back = f == INVALID_HANDLE ? "" : FileReadString(f); if(f != INVALID_HANDLE) FileClose(f);
   if(back != s || !FileMove(tmp, FILE_COMMON, StateFile(), FILE_COMMON | FILE_REWRITE)) return false;   // full disk: keep the old good file
   dirty = false; savedPeak = g.peak; return true;
  }
long Today() { return (long)(TimeCurrent() / 86400); }           // last quote time, in broker time: immune to the VPS clock

//--- safety gates ---------------------------------------------------------------------------------
bool Demo() { return tester || AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO; }
bool Allowed() { return Demo() || InpRemote; }
string Who()   // server + login as a safe file name; odd characters become ~hex so two servers never share a name
  {
   string a = AccountInfoString(ACCOUNT_SERVER), o = "";
   for(int i = 0; i < StringLen(a); i++) { ushort c = StringGetCharacter(a, i); o += (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '-' ? ShortToString(c) : StringFormat("~%04X", c); }
   return o + "_" + (string)AccountInfoInteger(ACCOUNT_LOGIN);
  }
// Equity, balance and floating profit must agree; right after a reconnect they may not.
bool Coherent()
  {
   double b = AccountInfoDouble(ACCOUNT_BALANCE), e = AccountInfoDouble(ACCOUNT_EQUITY), x = b + AccountInfoDouble(ACCOUNT_CREDIT) + AccountInfoDouble(ACCOUNT_PROFIT);
   return tester || (IsNum(e) && IsNum(x) && MathAbs(e - x) <= 0.01 * MathMax(1, MathAbs(b)) && (b != 0 || e != 0));
  }
void Unlock() { if(hLock != INVALID_HANDLE) { FileClose(hLock); hLock = INVALID_HANDLE; } }

bool Offline()   // one alert per outage; short drops are normal
  {
   if(offSince == 0) offSince = Now();
   else if(offSince != 1 && Now() - offSince > STUCK) { offSince = 1; Journal("OFFLINE", "no broker connection for 10 minutes; open trades have only their stop. Check the internet, the login and that the account has not expired", true); }
   return false;
  }
// True only when connected to the same allowed account with state loaded. Account fields are meaningless before login, so nothing is trusted until then.
bool Ready()
  {
   if(tester && ready) return true;
   if(!tester && !TerminalInfoInteger(TERMINAL_CONNECTED)) { upSince = 0; return Offline(); }
   offSince = 0;
   if(!tester && (AccountInfoInteger(ACCOUNT_LOGIN) == 0 || (!ready && !Coherent()))) return false;
   if(!Allowed()) { who = Who(); Status(); Journal("REFUSED", "this is not a demo account"); if(InpPush) SendNotification("TrendGuard refused: not a demo account"); Alert("TrendGuard only runs on demo accounts"); ExpertRemove(); return false; }
   if(upSince == 0) { upSince = Now(); nextScan = 0; breachSince = 0; sync = WAITING; }
   if(!tester && Now() - upSince < SETTLE) return false;
   if(ready && Who() == who) return true;
   ready = false; stateBad = false; who = Who(); Unlock();
   if(!tester)
     { // exclusive file handle in the folder shared by all terminals on this machine; the system frees it if we crash
      hLock = FileOpen(StringFormat("TrendGuard_%s_%s.lock", who, Scope()), FILE_WRITE | FILE_BIN | FILE_COMMON);
      if(hLock == INVALID_HANDLE) { Note("another copy is already running for this account and symbol; waiting", true); who = ""; return false; }
     }
   if(!tester && FileIsExist(StateFile(), FILE_COMMON))
     {
      int f = FileOpen(StateFile(), FILE_READ | FILE_TXT | FILE_ANSI | FILE_COMMON); if(f == INVALID_HANDLE) { Note("state file is locked; waiting", true); who = ""; return false; }
      string s = FileReadString(f); FileClose(f); stateBad = !g.Unpack(s);
     }
   else
     {
      ulong m = 0; double led = 0, lcr = 0; bool got = HistorySelect(0, TimeCurrent() + 86400);
      for(int i = HistoryDealsTotal() - 1; got && i >= 0; i--)
        {
         ulong t = HistoryDealGetTicket(i); m = MathMax(m, t); double p = HistoryDealGetDouble(t, DEAL_PROFIT);
         if(HistoryDealGetInteger(t, DEAL_TYPE) == DEAL_TYPE_CREDIT) lcr += p; else led += p + HistoryDealGetDouble(t, DEAL_SWAP) + HistoryDealGetDouble(t, DEAL_COMMISSION) + HistoryDealGetDouble(t, DEAL_FEE);
        }
      if(!tester && (!got || MathAbs(led - AccountInfoDouble(ACCOUNT_BALANCE)) > 0.01 || MathAbs(lcr - AccountInfoDouble(ACCOUNT_CREDIT)) > 0.01))
        { if(Now() - upSince > 60000) Note("waiting for full account history before the first start", true); who = ""; return false; }
      g.Start(AccountInfoDouble(ACCOUNT_EQUITY), AccountInfoDouble(ACCOUNT_BALANCE), Today(), m, AccountInfoDouble(ACCOUNT_CREDIT));
      if(!Save()) { Note("cannot write state file; not trading", true); who = ""; return false; }
     }
   if(stateBad) { g.Start(AccountInfoDouble(ACCOUNT_EQUITY), AccountInfoDouble(ACCOUNT_BALANCE), Today(), 0, AccountInfoDouble(ACCOUNT_CREDIT)); Journal("ERROR", "state file damaged. New trades are blocked and loss limits are unknown; open trades keep their stop and normal exit. Inspect the file, then delete it to start fresh", true); }
   savedPeak = g.peak; lagSince = 0; nextScan = 0; sync = WAITING; ready = true; lastNote = "";
   Report(); return true;
  }

// Separates deposits/withdrawals from profit and loss by reading every new deal. Nothing is committed until the deals explain the balance exactly.
SYNC SyncFlows()
  {
   double bal = AccountInfoDouble(ACCOUNT_BALANCE), cr = AccountInfoDouble(ACCOUNT_CREDIT);
   bool changed = MathAbs(bal - g.balance) >= 0.005 || MathAbs(cr - g.credit) >= 0.005;
   if(tester ? !changed : Now() < nextScan && (!changed || sync != OK_SYNC)) return sync = tester ? OK_SYNC : sync;
   nextScan = Now() + (changed ? 1000 : 60000);
   // Replay new deals oldest first on a copy, so a deposit and a loss that arrive together are each judged at the right account size.
   Guard r = g; double flows = 0; bool got = HistorySelect(0, TimeCurrent() + 86400); int n = got ? HistoryDealsTotal() : 0;
   double open = AccountInfoDouble(ACCOUNT_PROFIT);   // MT5 keeps no equity history; the floating profit now is the best estimate of it at the moment of the flow
   for(int i = 0; i < n; i++)
     {
      ulong t = HistoryDealGetTicket(i); if(t <= g.lastDeal) continue;
      double p = HistoryDealGetDouble(t, DEAL_PROFIT), cost = HistoryDealGetDouble(t, DEAL_SWAP) + HistoryDealGetDouble(t, DEAL_COMMISSION) + HistoryDealGetDouble(t, DEAL_FEE); long ty = HistoryDealGetInteger(t, DEAL_TYPE);
      if(ty == DEAL_TYPE_CREDIT || ty == DEAL_TYPE_BALANCE || ty == DEAL_TYPE_BONUS) { r.Flow(r.balance + r.credit + open, p); flows += p; }
      if(ty == DEAL_TYPE_CREDIT) r.credit += p; else r.balance += p + cost;
      r.lastDeal = MathMax(r.lastDeal, t);
     }
   if(!got || (!tester && (MathAbs(r.balance - bal) > 0.01 || MathAbs(r.credit - cr) > 0.01)))
     {
      if(lagSince == 0) lagSince = Now();
      if(Now() - lagSince < STUCK) return sync = WAITING;
      Note("balance changed without a matching deal; new trades blocked", true); return sync = UNEXPLAINED;
     }
   lagSince = 0; bool news = changed || r.lastDeal != g.lastDeal; r.balance = bal; r.credit = cr; g = r;
   if(flows != 0) Journal("FLOW", DoubleToString(flows, 2));
   if(news) Save();
   nextScan = Now() + 60000; return sync = OK_SYNC;
  }

//--- position handling ----------------------------------------------------------------------------
int Mine(ulong &t[], bool &foreign)
  {
   ArrayResize(t, 0); foreign = false;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong k = PositionGetTicket(i); if(k == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)MAGIC) { foreign = true; continue; }
      int n = ArraySize(t); ArrayResize(t, n + 1); t[n] = k;
     }
   return ArraySize(t);
  }
// Our own orders the broker accepted but has not finished. Entries can be cancelled; closing orders are left to complete.
int Working(const bool cancelEntries, int &closing)
  {
   int n = 0; closing = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      ulong k = OrderGetTicket(i); if(k == 0 || OrderGetString(ORDER_SYMBOL) != _Symbol || OrderGetInteger(ORDER_MAGIC) != (long)MAGIC) continue;
      if(InpRemote ? OrderGetInteger(ORDER_POSITION_ID) != 0 : OrderGetInteger(ORDER_TYPE) == ORDER_TYPE_SELL) { closing++; continue; }   // the trend is long only: a sell can only be an exit
      n++; if(cancelEntries && Now() >= nextCancel && CanTrade()) trade.OrderDelete(k);
     }
   if(n > 0 && cancelEntries && Now() >= nextCancel) nextCancel = Now() + 5000;
   return n;
  }
bool UserStop() { return !tester && FileIsExist("TrendGuard.stop"); }   // the desktop app creates this file: close the trade, open no more
bool CanTrade()
  {
   return Allowed() && TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED) && AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) && AccountInfoInteger(ACCOUNT_TRADE_EXPERT);
  }
bool Open()   // inside one of the broker's trading sessions
  {
   MqlDateTime d; TimeToStruct(TimeCurrent(), d); int x = d.hour * 3600 + d.min * 60 + d.sec; datetime a, b;
   for(uint i = 0; SymbolInfoSessionTrade(_Symbol, (ENUM_DAY_OF_WEEK)d.day_of_week, i, a, b); i++) if(x >= (int)a && x < (int)b) return true;
   return false;
  }
// Once decided, a close is retried until the position is gone, across rejections, partial fills and restarts.
void CloseAll(const ulong &t[], const string why)
  {
   if(!g.exiting) { g.exiting = true; Save(); Journal("EXIT", why); }
   if(closingNow > 0) return;                                    // a close is already in progress
   if(Now() < nextExit) return; nextExit = Now() + 5000;
   if(!CanTrade()) { Note("cannot close: trading is disabled in the terminal or account", true); return; }
   for(int i = 0; i < ArraySize(t); i++)
     {
      bool sent = trade.PositionClose(t[i]); uint rc = trade.ResultRetcode();
      if(sent && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) Journal("CLOSE_SENT", StringFormat("#%I64u %.2f lots at %s (%u)", t[i], trade.ResultVolume(), DoubleToString(trade.ResultPrice(), _Digits), rc), true);
      else if(rc == TRADE_RETCODE_MARKET_CLOSED) { nextExit = Now() + 60000; Note("close waiting: market is closed", true); }   // do not flood the broker
      else Note(StringFormat("close #%I64u refused: %u %s", t[i], rc, trade.ResultRetcodeDescription()), true);
     }
  }
// Every position must have a stop on the broker's server, never looser than first intended. Repair it; if that fails, close.
bool Protected(const ulong &t[])
  {
   ulong weak[]; double tick = MathMax(SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE), SymbolInfoDouble(_Symbol, SYMBOL_POINT));
   for(int i = 0; i < ArraySize(t); i++)
     {
      if(!PositionSelectByTicket(t[i])) continue; double sl = PositionGetDouble(POSITION_SL);
      if(sl > 0 && g.stop <= 0) { g.stop = sl; Save(); }          // state was lost: the broker's stop is the best record
      bool buy = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      if(sl <= 0 || (buy ? sl < g.stop - 1.5 * tick : g.stop > 0 && sl > g.stop + 1.5 * tick)) { int n = ArraySize(weak); ArrayResize(weak, n + 1); weak[n] = t[i]; }
     }
   if(ArraySize(weak) == 0) { if(fixTries > 0) { fixTries = 0; lastNote = ""; if(ArraySize(t) > 0) Journal("STOP_OK", "stop is back in place", true); } return true; }
   if(Now() < nextFix) return false; nextFix = Now() + 2000;
   if(fixTries++ < 3 && g.stop > 0 && CanTrade())
     {
      for(int i = 0; i < ArraySize(weak); i++) trade.PositionModify(weak[i], g.stop, PositionSelectByTicket(weak[i]) ? PositionGetDouble(POSITION_TP) : 0); if(trade.ResultRetcode() == TRADE_RETCODE_MARKET_CLOSED) { fixTries = 0; nextFix = Now() + 60000; }
      Note("stop was missing or loosened; repairing", true); return false;
     }
   CloseAll(weak, "stop could not be restored"); return false;
  }

//--- market data ----------------------------------------------------------------------------------
double Tick(const double p) { double s = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE); return s > 0 ? NormalizeDouble(MathFloor(p / s + 1e-9) * s, _Digits) : NormalizeDouble(p, _Digits); }
bool Signals(double &f[], double &s[], double &atr, datetime &bar)
  {
   bar = iTime(_Symbol, PERIOD_H1, 0); int have = Bars(_Symbol, PERIOD_H1); if(bar == 0) return false;
   double a[]; ArraySetAsSeries(f, true); ArraySetAsSeries(s, true);
   if(!tester && !SeriesInfoInteger(_Symbol, PERIOD_H1, SERIES_SYNCHRONIZED)) return false;
   // Ask for the values first: the tester only calculates an indicator when it is read.
   if(CopyBuffer(hFast, 0, 1, 2, f) != 2 || CopyBuffer(hSlow, 0, 1, 2, s) != 2 || CopyBuffer(hAtr, 0, 1, 1, a) != 1) return false;
   if(have < MathMax(InpSlow * 5, InpAtr + 2) || BarsCalculated(hFast) < have || BarsCalculated(hSlow) < have || BarsCalculated(hAtr) < have) return false;
   if(iTime(_Symbol, PERIOD_H1, 0) != bar) return false;       // a new bar opened while reading
   atr = a[0]; return IsNum(f[0]) && IsNum(f[1]) && IsNum(s[0]) && IsNum(s[1]) && IsNum(atr) && atr > 0 && f[0] < DBL_MAX && s[0] < DBL_MAX && f[1] < DBL_MAX && s[1] < DBL_MAX && atr < DBL_MAX;
  }
// Did any bar closed since our trade opened call for an exit? Looking back catches a signal that came and went while we were offline.
bool ExitDue(const ulong &t[])
  {
   datetime from = 0; for(int i = 0; i < ArraySize(t); i++) if(PositionSelectByTicket(t[i])) { datetime o = (datetime)PositionGetInteger(POSITION_TIME); if(from == 0 || o < from) from = o; }
   int k = from == 0 ? 0 : iBarShift(_Symbol, PERIOD_H1, from); double f[], s[];
   if(k < 1 || CopyBuffer(hFast, 0, 1, k, f) != k || CopyBuffer(hSlow, 0, 1, k, s) != k) return false;
   for(int i = 0; i < k; i++) if(f[i] <= s[i]) return true;
   return false;
  }
// When this bar really began trading: after a weekend or daily break that is later than its nominal open.
datetime FirstPrice(const datetime bar)
  {
   static datetime forBar = 0, at = 0; datetime m[];
   if(forBar != bar && CopyTime(_Symbol, PERIOD_M1, bar, TimeCurrent(), m) > 0) { forBar = bar; at = m[0]; }
   return forBar == bar ? MathMax(at, bar) : bar;
  }
double LossPerLot(const double from, const double sl) { double p = 0; return OrderCalcProfit(ORDER_TYPE_BUY, _Symbol, 1.0, from, sl, p) ? -p : 0; }
double ValuePerLot(const double ask) { double p = 0; return OrderCalcProfit(ORDER_TYPE_BUY, _Symbol, 1.0, ask, ask * 1.01, p) ? p * 100 : 0; }

//--- entry ----------------------------------------------------------------------------------------
void Decide(const datetime bar, const string what, const bool push = false) { g.doneBar = (long)bar; Save(); Journal("SIGNAL", what, push); }

void TryEnter(const datetime bar, const double atr)
  {
   if(TimeCurrent() - FirstPrice(bar) > ENTRY_WINDOW) { Decide(bar, "skipped: too late, or conditions stayed bad"); return; }
   if(!CanTrade()) { Note("signal waiting: trading is disabled", true); return; }
   long mode = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE); if(mode != SYMBOL_TRADE_MODE_FULL && mode != SYMBOL_TRADE_MODE_LONGONLY) { Note("signal waiting: symbol not open for buying"); return; }
   if(!Open()) { Note("signal waiting: market is closed"); return; }
   MqlTick q; if(!SymbolInfoTick(_Symbol, q) || q.ask <= 0 || q.bid <= 0 || q.ask < q.bid) return;
   if(!tester && TimeCurrent() - q.time > 60) return;            // stale quote
   double spread = q.ask - q.bid, point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   if(spread > InpMaxSpreadAtr * atr) { Note("signal waiting: spread is wide"); return; }
   double eq = AccountInfoDouble(ACCOUNT_EQUITY), sl = Tick(q.ask - InpStopAtr * atr);
   if(sl <= 0 || q.bid - sl <= SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * point) { Decide(bar, "skipped: stop closer than broker allows"); return; }
   double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), vmax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX), lim = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_LIMIT);
   if(lim > 0) vmax = MathMin(vmax, lim);
   double budget = eq * InpRiskPct / 100, loss = LossPerLot(q.ask + spread, sl);   // one extra spread of room for a slightly worse fill
   double lots = LotsForRisk(budget, loss, ValuePerLot(q.ask), eq * InpMaxLeverage, vmin, vmax, SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP));
   if(lots <= 0) { Decide(bar, StringFormat("skipped: smallest trade risks %.2f, limit is %.2f %s", loss * vmin, budget, AccountInfoString(ACCOUNT_CURRENCY)), true); return; }
   double margin = 0; if(!OrderCalcMargin(ORDER_TYPE_BUY, _Symbol, lots, q.ask, margin) || margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE) * 0.5) { Decide(bar, "skipped: not enough free margin", true); return; }
   // Write the decision first. If we crash or the reply is lost, the signal is spent: a missed trade is fine, a duplicate is not.
   g.doneBar = (long)bar; g.stop = sl; g.exiting = false; if(!Save()) { Note("cannot write state file; not trading", true); return; }
   trade.SetDeviationInPoints((ulong)MathMax(10, MathCeil(spread / point)));
   bool ok = trade.Buy(lots, _Symbol, q.ask, sl, 0, "TrendGuard"); uint rc = trade.ResultRetcode();
   if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED))
     {
      double px = trade.ResultPrice() > 0 ? trade.ResultPrice() : q.ask;
      Journal("BUY_SENT", StringFormat("%.2f lots at %s stop %s risk %.2f of %.2f allowed (%u)", trade.ResultVolume(), DoubleToString(px, _Digits), DoubleToString(sl, _Digits), LossPerLot(px, sl) * trade.ResultVolume(), budget, rc), true);
     }
   else Journal("SIGNAL", StringFormat("order not confirmed: %u %s; not resent", rc, trade.ResultRetcodeDescription()), true);
  }

void MoveTo(const string symbol) { if(SymbolSelect(symbol, true)) { Journal("MARKET", symbol); Save(); ChartSetSymbolPeriod(0, symbol, PERIOD_H1); } }

//--- main loop ------------------------------------------------------------------------------------
void Step(const bool tick)
  {
   if(InpRemote) ReadOrder();
   if(!Ready()) return;
   if(InpRemote)
     {
      string held = Held(); if(held != "" && held != _Symbol) { MoveTo(held); return; }   // a restart opens the gold chart: go back to the open trade first
      if(!order.ok) Note("no valid order from the web app; no new trades", true);
      if((g.halted || stateBad) && held == "" && Coherent() && order.reset > (long)FileGetInteger(StateFile(), FILE_MODIFY_DATE, true))
        { // "Start again". The day's limit stays.
         if(stateBad) FileDelete(StateFile(), FILE_COMMON);
         else { g.halted = false; g.exiting = false; g.peak = AccountInfoDouble(ACCOUNT_EQUITY); breachSince = 0; Save(); Journal("RESET", "started again by the user", true); }
        }
     }
   if(!tester && (g.halted || stateBad) && !FileIsExist(StateFile(), FILE_COMMON)) { Journal("RESET", "state file deleted by the user; starting fresh", true); ready = false; who = ""; return; }
   ulong mine[]; bool foreign; int n = Mine(mine, foreign);
   double f[], s[], atr = 0; datetime bar = 0; bool data = InpRemote ? order.ok : Signals(f, s, atr, bar);
   bool down = InpRemote ? OpenedBefore(mine, order.closeBefore) : data && (f[0] <= s[0] || ExitDue(mine)); bool stop = UserStop(); int working = Working(g.halted || g.exiting || down || stop, closingNow);
   // 1. Decisions already made, and protection. These never wait for history or account checks.
   if(n == 0 && working == 0 && closingNow == 0 && g.exiting) { g.exiting = false; Save(); }
   if(n > 0 && (g.halted || g.exiting || stop)) CloseAll(mine, stop ? "stopped by the user" : "drawdown halt");
   bool safe = Protected(mine);
   if(n > 0 && down) CloseAll(mine, InpRemote ? "the web app asked" : "trend ended");
   // 2. Loss limits.
   if(SyncFlows() != OK_SYNC || !Coherent()) { breachSince = 0; if(!Coherent()) Note("account figures do not add up; new trades wait"); return; }   // broker stops still protect
   double eq = AccountInfoDouble(ACCOUNT_EQUITY); long oldDay = g.day; bool wasBlocked = g.dayBlocked;
   if(Today() > oldDay) { if(!tester) Journal("DAY", StringFormat("equity %.2f, previous day %+.2f%%, below peak %.2f%%, %s", eq, -g.DayLoss(eq) * 100, MathMax(0, g.Drawdown(eq)) * 100, g.halted ? "HALTED" : stateBad ? "BLOCKED" : "running"), true); }
   g.Mark(eq, Today(), (InpRemote ? order.dayPct : InpDayLossPct) / 100);
   if(g.Drawdown(eq) * 100 < (InpRemote ? order.totalPct : InpMaxDDPct) || stateBad) breachSince = 0; else if(breachSince == 0) breachSince = Now();
   if(!g.halted && breachSince > 0 && Now() - breachSince >= CONFIRM)
     { g.halted = true; Save(); Journal("HALT", StringFormat("equity is %.2f%% below its peak; bot stopped until the state file is deleted", g.Drawdown(eq) * 100), true); if(n > 0) CloseAll(mine, "drawdown halt"); }
   if(g.day != oldDay || g.dayBlocked != wasBlocked || g.peak > savedPeak * 1.001 || ((dirty || g.peak > savedPeak) && Now() > nextSave))
     { nextSave = Now() + 60000; if(!Save() && !stateBad) { nextSave = Now() + 5000; Note("cannot write state file; not trading", true); } }
   // 3. New trades: only when everything above is clean.
   if(g.halted) { Note("halted"); return; }
   if(stop) return;
   if(!data || stateBad || !safe || breachSince > 0) return;
   if(InpRemote) { if(n == 0 && working == 0 && closingNow == 0) Follow(foreign, tick); return; }
   if((long)bar <= g.doneBar || !CrossedUp(f[0], s[0], f[1], s[1])) return;
   if(n > 0 || working > 0 || closingNow > 0) { Decide(bar, "ignored: already in a trade"); return; }
   if(foreign) { Decide(bar, "skipped: someone else has a position on this symbol", true); return; }
   if(g.dayBlocked) { Decide(bar, "skipped: daily loss limit", true); return; }
   if(tick) TryEnter(bar, atr);                                  // only on a fresh price: if quotes freeze, so does the broker clock used for the checks
  }

// Opens the trade the web app ordered, once, if it is still fresh and inside the loss limit.
void Follow(const bool foreign, const bool tick)
  {
   if(order.symbol != _Symbol) { if(!g.exiting) MoveTo(order.symbol); return; }
   if(order.side == 0 || order.id <= g.doneBar) return; datetime id = (datetime)order.id;
   if(order.paused) { Decide(id, "skipped: paused"); return; }
   if(foreign) { Decide(id, "skipped: someone else has a position on this symbol", true); return; }
   if(g.dayBlocked) { Decide(id, "skipped: daily loss limit", true); return; }
   if(TimeCurrent() > order.expires) { Decide(id, "skipped: too late"); return; }
   if(!tick) return;                                             // only on a fresh price
   if(!CanTrade()) { Note("signal waiting: trading is disabled", true); return; }
   if(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL || !Open()) { Note("signal waiting: market is closed"); return; }
   MqlTick q; if(!SymbolInfoTick(_Symbol, q) || q.ask <= 0 || q.bid <= 0 || q.ask < q.bid || TimeCurrent() - q.time > 60) return;
   bool buy = order.side > 0; double px = buy ? q.ask : q.bid, spread = q.ask - q.bid, dir = buy ? 1 : -1, sl = Tick(px - dir * order.stop), tp = order.profit > 0 ? Tick(px + dir * order.profit) : 0;
   if(spread > order.stop / 2) { Note("signal waiting: spread is wide"); return; }
   if(sl <= 0 || order.stop - spread <= SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * SymbolInfoDouble(_Symbol, SYMBOL_POINT)) { Decide(id, "skipped: stop closer than broker allows"); return; }
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), lots = FloorToStep(order.lot, step), p = 0, margin = 0; ENUM_ORDER_TYPE type = buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(lots < SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN) - 1e-9 || lots > SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX) || MathAbs(lots - order.lot) > 1e-6) { Decide(id, "skipped: the broker does not allow this lot size", true); return; }
   if(!OrderCalcProfit(type, _Symbol, lots, px, sl, p) || -p > order.maxLoss * 1.01) { Decide(id, StringFormat("skipped: this trade risks %.2f, limit is %.2f", -p, order.maxLoss), true); return; }   // 1%: the web app prices the stop a moment earlier
   double eq = AccountInfoDouble(ACCOUNT_EQUITY), cent = 0.005;
   if(eq + p < g.dayBase * (1 - order.dayPct / 100) - cent) { Decide(id, "skipped: a loss would go over today's limit", true); return; }
   if(eq + p < g.peak * (1 - order.totalPct / 100) - cent) { Decide(id, "skipped: a loss would go over the total limit", true); return; }
   if(!OrderCalcMargin(type, _Symbol, lots, px, margin) || margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE) * 0.5) { Decide(id, "skipped: not enough free margin", true); return; }
   g.doneBar = order.id; g.stop = sl; g.exiting = false; if(!Save()) { Note("cannot write state file; not trading", true); return; }   // spent before it is sent: never a duplicate
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT), room = (order.maxLoss * 1.01 / MathMax(-p, 0.01) - 1) * MathAbs(px - sl) / point;   // a worse price may not push the loss over the limit
   trade.SetDeviationInPoints((ulong)MathMax(0, MathMin(room, MathMax(10, MathCeil(spread / point)))));
   bool ok = trade.PositionOpen(_Symbol, type, lots, px, sl, tp, "TrendGuard"); uint rc = trade.ResultRetcode();
   if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED)) Journal(buy ? "BUY_SENT" : "SELL_SENT", StringFormat("%.2f lots at %s stop %s risk %.2f of %.2f allowed (%u)", lots, DoubleToString(trade.ResultPrice(), _Digits), DoubleToString(sl, _Digits), -p, order.maxLoss, rc), true);
   else Journal("SIGNAL", StringFormat("order not confirmed: %u %s; not resent", rc, trade.ResultRetcodeDescription()), true);
  }

double Need()   // equity at which the smallest lot fits the risk limit right now; 0 while unknown
  {
   MqlTick q; double f[], s[], atr = 0; datetime bar; if(!Signals(f, s, atr, bar) || !SymbolInfoTick(_Symbol, q) || q.ask <= 0) return 0;
   return LossPerLot(q.ask + q.ask - q.bid, Tick(q.ask - InpStopAtr * atr)) * SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN) / (InpRiskPct / 100);
  }
void Report()
  {
   double need = Need(); string size = need > 0 ? StringFormat("; smallest trade now needs equity of about %.0f", need) : "";
   Journal("START", StringFormat("equity %.2f %s, %s lots min, contract %.0f%s", AccountInfoDouble(ACCOUNT_EQUITY), AccountInfoString(ACCOUNT_CURRENCY), DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), 2), SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE), size), true);
  }
// Read-only snapshot for the desktop app. Nothing in the bot depends on it.
void Status()
  {
   if(tester) return;
   ulong t[]; bool foreign; int n = Mine(t, foreign); double lots = 0, pl = 0, from = 0, sl = 0, risk = 0; int side = 0;
   for(int i = 0; i < n; i++) if(PositionSelectByTicket(t[i])) { lots += PositionGetDouble(POSITION_VOLUME); pl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP); from = PositionGetDouble(POSITION_PRICE_OPEN); sl = PositionGetDouble(POSITION_SL); bool buy = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY; side = buy ? 1 : -1; double p = 0; if(sl > 0 && OrderCalcProfit(buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, PositionGetDouble(POSITION_VOLUME), from, sl, p)) risk -= p; }
   string o = "currency=" + AccountInfoString(ACCOUNT_CURRENCY) + StringFormat("\nlogin=%I64d\nconnected=%d\ndemo=%d\nready=%d\ncantrade=%d\nhalted=%d\nbad=%d\nday=%d\nopen=%d\nforeign=%d\nstop=%d\nneed=%.0f\n", AccountInfoInteger(ACCOUNT_LOGIN), TerminalInfoInteger(TERMINAL_CONNECTED), Demo(), ready, CanTrade(), ready && g.halted, stateBad, ready && g.dayBlocked, Open(), foreign, UserStop(), Need());
   o += StringFormat("balance=%.2f\nequity=%.2f\npositions=%d\nlots=%.2f\nprofit=%.2f\nfrom=%.2f\nsl=%.2f\nprice=%.2f\nnote=%s\n", AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY), n, lots, pl, from, sl, SymbolInfoDouble(_Symbol, SYMBOL_BID), Clean(lastNote));
   o += StringFormat("symbol=%s\nside=%d\nrisk=%.2f\ndaystart=%.2f\npeak=%.2f\ntime=%I64d\n", _Symbol, side, risk, g.dayBase, g.peak, (long)TimeGMT());
   int got = 0; double paid = 0; if(HistorySelect(0, TimeCurrent() + 86400)) for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong k = HistoryDealGetTicket(i); long ty = HistoryDealGetInteger(k, DEAL_TYPE); if(ty == DEAL_TYPE_BALANCE || ty == DEAL_TYPE_CREDIT || ty == DEAL_TYPE_BONUS) paid += HistoryDealGetDouble(k, DEAL_PROFIT);
      if(got >= 20 || HistoryDealGetString(k, DEAL_SYMBOL) != _Symbol || HistoryDealGetInteger(k, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      o += StringFormat("trade=%I64d|%.2f\n", HistoryDealGetInteger(k, DEAL_TIME), HistoryDealGetDouble(k, DEAL_PROFIT) + HistoryDealGetDouble(k, DEAL_SWAP) + HistoryDealGetDouble(k, DEAL_COMMISSION) + HistoryDealGetDouble(k, DEAL_FEE)); got++;
     }
   int f = FileOpen("TrendGuard.tmp", FILE_WRITE | FILE_TXT | FILE_ANSI); if(f == INVALID_HANDLE) return;
   FileWriteString(f, o + StringFormat("paid=%.2f\n", paid) + "end=1\n"); FileClose(f); FileMove("TrendGuard.tmp", 0, "TrendGuard.status", FILE_REWRITE);
  }

int OnInit()
  {
   tester = (bool)MQLInfoInteger(MQL_TESTER);
   if(!(InpRiskPct > 0 && InpRiskPct <= 1 && InpFast >= 2 && InpSlow > InpFast && InpSlow <= 500 && InpAtr >= 2 && InpAtr <= 500 && InpStopAtr >= 1 && InpStopAtr <= 10 && InpDayLossPct > 0 && InpDayLossPct <= 10
        && InpMaxDDPct > 0 && InpMaxDDPct <= 30 && InpMaxSpreadAtr > 0 && InpMaxLeverage > 0 && InpMaxLeverage <= 10)) { Print("TrendGuard: an input is outside its safe range"); return INIT_PARAMETERS_INCORRECT; }
   hFast = iMA(_Symbol, PERIOD_H1, InpFast, 0, MODE_EMA, PRICE_CLOSE); hSlow = iMA(_Symbol, PERIOD_H1, InpSlow, 0, MODE_EMA, PRICE_CLOSE); hAtr = iATR(_Symbol, PERIOD_H1, InpAtr);
   if(hFast == INVALID_HANDLE || hSlow == INVALID_HANDLE || hAtr == INVALID_HANDLE) return INIT_FAILED;
   trade.SetExpertMagicNumber((long)MAGIC); trade.SetTypeFillingBySymbol(_Symbol); trade.LogLevel(LOG_LEVEL_ERRORS);
   ready = false; upSince = 0; who = ""; if(order.totalPct <= 0) { order.dayPct = 100; order.totalPct = 100; }   // until the first order: only the broker's stop
   if(!tester) EventSetTimer(1);
   return INIT_SUCCEEDED;
  }
void OnDeinit(const int reason)
  {
   EventKillTimer(); if(ready && (dirty || g.peak > savedPeak) && FileIsExist(StateFile(), FILE_COMMON)) Save(); Unlock();
   IndicatorRelease(hFast); IndicatorRelease(hSlow); IndicatorRelease(hAtr);
  }
void OnTick() { Step(true); }
void OnTimer() { Step(false); SendPush(); Status(); if(InpRemote) Publish(); }
void OnTradeTransaction(const MqlTradeTransaction &t, const MqlTradeRequest &r, const MqlTradeResult &x) { if(t.type == TRADE_TRANSACTION_DEAL_ADD) nextScan = 0; }
