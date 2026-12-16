// Optional AI observer. A separate program on its own chart: it contains no trading calls and TrendGuard never reads its output,
// so it cannot open, block, size, delay or close a trade. It logs a prediction for each TrendGuard entry so its value can be measured later.
// Needs: URL allowed in Tools > Options > Expert Advisors, and the API key as the only line of MQL5/Files/advisor.key.
// Sends market facts only, never account data.
#property version "1.10"
#property strict
input string InpUrl   = "https://api.groq.com/openai/v1/chat/completions"; // OpenAI-compatible endpoint
input string InpModel = "openai/gpt-oss-120b";                             // Model name
input long   InpMagic = 260115;                                            // TrendGuard's magic number
ulong seen = 0; int hAtr = INVALID_HANDLE; bool started = false;

string Key()
  {
   int f = FileOpen("advisor.key", FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ); if(f == INVALID_HANDLE) return "";
   string k = FileReadString(f); FileClose(f); StringTrimLeft(k); StringTrimRight(k); return k;
  }
string Esc(string s) { StringReplace(s, "\\", " "); StringReplace(s, "\"", " "); StringReplace(s, "\r", " "); StringReplace(s, "\n", " "); return s; }
string Events()
  {
   MqlCalendarValue v[]; string out = ""; datetime now = TimeTradeServer(); int n = 0;
   if(!CalendarValueHistory(v, now, now + 86400, NULL, "USD")) return "unknown";
   for(int i = 0; i < ArraySize(v) && n < 8; i++)
     { MqlCalendarEvent e; if(CalendarEventById(v[i].event_id, e) && e.importance == CALENDAR_IMPORTANCE_HIGH) { out += StringFormat("%s in %d min; ", Esc(e.name), (int)((v[i].time - now) / 60)); n++; } }
   return n ? out : "none";
  }
// The "content" string of the reply, up to its closing quote. Empty if there is none.
string Content(const string txt)
  {
   int c = StringFind(txt, "\"content\""); if(c < 0) return ""; c += 9;
   while(c < StringLen(txt) && (StringGetCharacter(txt, c) == ' ' || StringGetCharacter(txt, c) == ':')) c++;
   if(StringGetCharacter(txt, c) != '"') return "";
   string out = ""; for(int i = c + 1; i < StringLen(txt) && i < c + 2000; i++)
     { ushort ch = StringGetCharacter(txt, i); if(ch == '"') return out; if(ch == '\\') { i++; out += " "; continue; } out += ShortToString(ch); }
   return "";
  }
// "P=0.37; reason" -> "0.37,reason". Anything else is an error, never a guess.
string Parse(const string txt)
  {
   string s = Content(txt); int p = StringFind(s, "P="), e = StringFind(s, ";", p + 1); if(p < 0 || e < 0 || e - p > 10) return "error,unexpected reply";
   string num = StringSubstr(s, p + 2, e - p - 2); StringTrimRight(num); int dots = 0;
   for(int i = 0; i < StringLen(num); i++) { ushort ch = StringGetCharacter(num, i); if(ch == '.') dots++; else if(ch < '0' || ch > '9') return "error,bad number"; }
   double pr = StringToDouble(num); if(StringLen(num) == dots || dots > 1 || pr > 1) return "error,bad number";
   string why = Esc(StringSubstr(s, e + 1, 120)); StringReplace(why, ",", " "); return DoubleToString(pr, 2) + "," + why;
  }
string Ask(const string facts)
  {
   string key = Key(); if(key == "") return "error,no advisor.key file";
   string body = "{\"model\":\"" + Esc(InpModel) + "\",\"temperature\":0,\"messages\":[{\"role\":\"user\",\"content\":\"A gold trend-following long was just opened. " + facts +
                 " Estimate the probability that it ends at its stop loss. Reply with only: P=<number 0 to 1>; <reason, max 15 words>\"}]}";
   char post[], res[]; string hdr; int n = StringToCharArray(body, post, 0, WHOLE_ARRAY, CP_UTF8); if(n > 0) ArrayResize(post, n - 1);
   ResetLastError(); int code = WebRequest("POST", InpUrl, "Content-Type: application/json\r\nAuthorization: Bearer " + key + "\r\n", 15000, post, res, hdr);
   return code == 200 ? Parse(CharArrayToString(res, 0, WHOLE_ARRAY, CP_UTF8)) : StringFormat("error,http %d err %d", code, GetLastError());
  }
int OnInit() { hAtr = iATR(_Symbol, PERIOD_H1, 14); EventSetTimer(10); return hAtr == INVALID_HANDLE ? INIT_FAILED : INIT_SUCCEEDED; }
void OnDeinit(const int reason) { EventKillTimer(); IndicatorRelease(hAtr); }
void OnTick() {}
void OnTimer()
  {
   if(!TerminalInfoInteger(TERMINAL_CONNECTED) || !HistorySelect(TimeCurrent() - 3 * 86400, TimeCurrent() + 86400)) return;
   ulong top = seen, pos = 0; double price = 0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong t = HistoryDealGetTicket(i); if(t <= seen) continue; top = MathMax(top, t);
      if(HistoryDealGetInteger(t, DEAL_MAGIC) == InpMagic && HistoryDealGetString(t, DEAL_SYMBOL) == _Symbol && HistoryDealGetInteger(t, DEAL_ENTRY) == DEAL_ENTRY_IN) { pos = HistoryDealGetInteger(t, DEAL_POSITION_ID); price = HistoryDealGetDouble(t, DEAL_PRICE); }
     }
   seen = top; if(!started) { started = true; return; }          // entries from before we started are not new
   double a[], c1 = iClose(_Symbol, PERIOD_H1, 25), c2 = iClose(_Symbol, PERIOD_H1, 116); if(pos == 0 || c1 <= 0 || c2 <= 0 || CopyBuffer(hAtr, 0, 1, 1, a) != 1) return;
   string r = Ask(StringFormat("Price %.2f, 24-bar change %.2f%%, 115-bar change %.2f%%, hourly ATR %.2f%%. High-impact USD events in 24h: %s.", price, (price / c1 - 1) * 100, (price / c2 - 1) * 100, a[0] / price * 100, Events()));
   Print("AI ", pos, " ", r); int f = FileOpen("TrendGuard_AI.csv", FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if(f != INVALID_HANDLE) { FileSeek(f, 0, SEEK_END); FileWriteString(f, TimeToString(TimeCurrent()) + "," + (string)pos + "," + InpModel + "," + r + "\r\n"); FileClose(f); }
  }
