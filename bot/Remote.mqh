// Files shared with the web app, in MQL5/Files. The web app writes TrendGuard.order; the bot writes everything else.
// Times are Unix seconds in broker time, which is UTC at Exness.
struct Order
  {
   bool   ok;            // complete and within hard limits
   string symbol;
   bool   paused;
   double lot, maxLoss;  // volume, and the most one trade may lose in account currency
   double dayPct, totalPct;
   long   closeBefore;   // close trades opened before this moment
   long   reset;         // start again after a halt that is older than this
   long   id, expires;   // the candle that gave the signal; an id is traded at most once
   int    side;          // 1 buy, -1 sell, 0 nothing to open
   double stop, profit;  // distances in price; profit 0 = none
  };
Order order;

bool OpenedBefore(const ulong &t[], const long moment)
  {
   for(int i = 0; i < ArraySize(t); i++) if(PositionSelectByTicket(t[i]) && PositionGetInteger(POSITION_TIME) < moment) return true;
   return false;
  }
void ReadOrder()
  {
   Order o; ZeroMemory(o); bool end = false;
   int f = FileOpen("TrendGuard.order", FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ | FILE_SHARE_WRITE); if(f == INVALID_HANDLE) return;   // being replaced right now: keep the last one
   while(!FileIsEnding(f))
     {
      string l = FileReadString(f); int c = StringFind(l, "="); if(c < 1) continue; string k = StringSubstr(l, 0, c), v = StringSubstr(l, c + 1);
      if(k == "symbol") o.symbol = v; else if(k == "paused") o.paused = v != "0"; else if(k == "lot") o.lot = StringToDouble(v); else if(k == "maxloss") o.maxLoss = StringToDouble(v);
      else if(k == "day") o.dayPct = StringToDouble(v); else if(k == "total") o.totalPct = StringToDouble(v); else if(k == "closebefore") o.closeBefore = StringToInteger(v); else if(k == "reset") o.reset = StringToInteger(v);
      else if(k == "id") o.id = StringToInteger(v); else if(k == "expires") o.expires = StringToInteger(v); else if(k == "side") o.side = (int)StringToInteger(v);
      else if(k == "stop") o.stop = StringToDouble(v); else if(k == "profit") o.profit = StringToDouble(v); else if(k == "end") end = v == "1";
     }
   FileClose(f); if(!end) return;
   o.ok = o.symbol != "" && o.lot > 0 && o.lot <= 100 && o.maxLoss > 0 && o.dayPct > 0 && o.dayPct <= 100 && o.totalPct > 0 && o.totalPct <= 100 && MathAbs(o.side) <= 1 && o.profit >= 0 && (o.side == 0 || (o.stop > 0 && o.id > 0 && o.expires >= o.id));
   // An order with impossible values only stops new trades. Closing, starting again and the last good limits still count.
   if(o.ok) order = o; else { order.ok = false; order.closeBefore = o.closeBefore; order.reset = o.reset; }
  }
// The symbol that has our open trade or unfinished order: this chart's own first, "" if there is none. The bot only looks after its own chart.
string Held()
  {
   string other = "", s;
   for(int i = PositionsTotal() - 1; i >= 0; i--) if(PositionGetTicket(i) != 0 && PositionGetInteger(POSITION_MAGIC) == (long)MAGIC) { s = PositionGetString(POSITION_SYMBOL); if(s == _Symbol) return s; other = s; }
   for(int i = OrdersTotal() - 1; i >= 0; i--) if(OrderGetTicket(i) != 0 && OrderGetInteger(ORDER_MAGIC) == (long)MAGIC) { s = OrderGetString(ORDER_SYMBOL); if(s == _Symbol) return s; other = s; }
   return other;
  }

bool Write(const string name, const string text)
  {
   int f = FileOpen(name + ".tmp", FILE_WRITE | FILE_TXT | FILE_ANSI); if(f == INVALID_HANDLE) return false;
   bool all = FileWriteString(f, text) >= (uint)StringLen(text); FileClose(f);   // a full disk must not replace a good file
   return all && FileMove(name + ".tmp", 0, name, FILE_REWRITE);
  }
// Closed candles for the web app's rules and previews, and finished trades for its reports. Written only when they change.
void Publish()
  {
   static string names[] = {"XAUUSDm", "USDJPYm"}; static ENUM_TIMEFRAMES frames[] = {PERIOD_M1, PERIOD_M5, PERIOD_M15, PERIOD_H1}; static datetime done[8]; static int deals = -1;
   if(!TerminalInfoInteger(TERMINAL_CONNECTED)) return;
   for(int i = 0; i < 8; i++)
     {
      string n = names[i / 4]; ENUM_TIMEFRAMES tf = frames[i % 4]; SymbolSelect(n, true); datetime bar = iTime(n, tf, 0); if(bar == 0 || bar == done[i]) continue;
      MqlRates r[]; if(!SeriesInfoInteger(n, tf, SERIES_SYNCHRONIZED) || CopyRates(n, tf, 1, 460, r) != 460 || iTime(n, tf, 0) != bar) continue;
      int d = (int)SymbolInfoInteger(n, SYMBOL_DIGITS); string o = "";
      for(int k = 0; k < 460; k++) o += StringFormat("%I64d,%s,%s,%s,%s\n", (long)r[k].time, DoubleToString(r[k].open, d), DoubleToString(r[k].high, d), DoubleToString(r[k].low, d), DoubleToString(r[k].close, d));
      if(Write(StringFormat("TrendGuard.%s.%d", n, PeriodSeconds(tf) / 60), o + "end\n")) done[i] = bar;
     }
   if(!HistorySelect(0, TimeCurrent() + 86400) || HistoryDealsTotal() == deals) return;
   int total = HistoryDealsTotal(); string o = ""; ulong ins[]; int c = 0;
   for(int i = 0; i < total; i++)
     {
      ulong k = HistoryDealGetTicket(i); long e = HistoryDealGetInteger(k, DEAL_ENTRY);
      if(HistoryDealGetInteger(k, DEAL_MAGIC) == (long)MAGIC && e == DEAL_ENTRY_IN) { ArrayResize(ins, c + 1, 256); ins[c++] = k; }
      if(e != DEAL_ENTRY_OUT) continue; long pos = HistoryDealGetInteger(k, DEAL_POSITION_ID);
      for(int j = c - 1; j >= 0; j--) if(HistoryDealGetInteger(ins[j], DEAL_POSITION_ID) == pos)
        {
         double p = HistoryDealGetDouble(k, DEAL_PROFIT) + HistoryDealGetDouble(k, DEAL_SWAP) + HistoryDealGetDouble(k, DEAL_COMMISSION) + HistoryDealGetDouble(k, DEAL_FEE);
         o += StringFormat("%s,%s,%.2f,%I64d,%I64d,%.5f,%.5f,%.2f\n", HistoryDealGetString(k, DEAL_SYMBOL), HistoryDealGetInteger(ins[j], DEAL_TYPE) == DEAL_TYPE_BUY ? "buy" : "sell", HistoryDealGetDouble(k, DEAL_VOLUME), HistoryDealGetInteger(ins[j], DEAL_TIME), HistoryDealGetInteger(k, DEAL_TIME), HistoryDealGetDouble(ins[j], DEAL_PRICE), HistoryDealGetDouble(k, DEAL_PRICE), p); break;
        }
     }
   if(Write("TrendGuard.trades", o + "end\n")) deals = total;
  }
