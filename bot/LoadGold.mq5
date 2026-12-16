// Test helper: turns MQL5/Files/gold.csv (unix,o,h,l,c hourly) into custom symbol GOLDTEST so the Strategy Tester can replay it.
// Each hour is stored as one M1 bar, so prices inside the hour are only open/high/low/close.
void OnStart()
  {
   string s = "GOLDTEST"; CustomSymbolCreate(s, "Test"); int out = FileOpen("LoadGold.txt", FILE_WRITE | FILE_TXT | FILE_ANSI);
   CustomSymbolSetInteger(s, SYMBOL_DIGITS, 2); CustomSymbolSetDouble(s, SYMBOL_POINT, .01); CustomSymbolSetDouble(s, SYMBOL_TRADE_TICK_SIZE, .01); CustomSymbolSetDouble(s, SYMBOL_TRADE_TICK_VALUE, 1);
   CustomSymbolSetDouble(s, SYMBOL_TRADE_CONTRACT_SIZE, 100); CustomSymbolSetInteger(s, SYMBOL_TRADE_CALC_MODE, SYMBOL_CALC_MODE_CFDLEVERAGE); CustomSymbolSetInteger(s, SYMBOL_TRADE_MODE, SYMBOL_TRADE_MODE_FULL);
   CustomSymbolSetString(s, SYMBOL_CURRENCY_BASE, "USD"); CustomSymbolSetString(s, SYMBOL_CURRENCY_PROFIT, "USD"); CustomSymbolSetString(s, SYMBOL_CURRENCY_MARGIN, "USD");
   CustomSymbolSetDouble(s, SYMBOL_VOLUME_MIN, .01); CustomSymbolSetDouble(s, SYMBOL_VOLUME_STEP, .01); CustomSymbolSetDouble(s, SYMBOL_VOLUME_MAX, 200);
   CustomSymbolSetInteger(s, SYMBOL_SPREAD_FLOAT, true); CustomSymbolSetInteger(s, SYMBOL_FILLING_MODE, SYMBOL_FILLING_FOK | SYMBOL_FILLING_IOC); CustomSymbolSetInteger(s, SYMBOL_SWAP_MODE, SYMBOL_SWAP_MODE_DISABLED);
   for(int d = 0; d < 7; d++) { CustomSymbolSetSessionQuote(s, (ENUM_DAY_OF_WEEK)d, 0, 0, 86400); CustomSymbolSetSessionTrade(s, (ENUM_DAY_OF_WEEK)d, 0, 0, 86400); }
   MqlRates r[]; ArrayResize(r, 130000); int n = 0, f = FileOpen("gold.csv", FILE_READ | FILE_CSV | FILE_ANSI, ',');
   while(f != INVALID_HANDLE && !FileIsEnding(f) && n < 130000)
     { r[n].time = (datetime)StringToInteger(FileReadString(f)); r[n].open = FileReadNumber(f); r[n].high = FileReadNumber(f); r[n].low = FileReadNumber(f); r[n].close = FileReadNumber(f); r[n].tick_volume = 4; r[n].real_volume = 0; r[n].spread = 30; if(r[n].time > 0) n++; }
   ArrayResize(r, n); int k = CustomRatesUpdate(s, r); SymbolSelect(s, true);
   FileWriteString(out, StringFormat("read %d wrote %d err %d", n, k, GetLastError())); FileClose(out);
  }
