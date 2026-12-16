// Pure decision logic: no terminal, account or order calls, so TestCore.mq5 can prove it offline.
#property strict

bool IsNum(const double x) { return MathIsValidNumber(x); }

double FloorToStep(const double v, const double step)
  {
   if(!IsNum(v) || !IsNum(step) || step <= 0 || v <= 0) return 0;
   return NormalizeDouble(MathFloor(v / step + 1e-9) * step, 8);
  }

// Largest volume whose stop-out loss fits riskMoney and whose notional fits maxNotional. 0 = skip the trade; never rounds up.
double LotsForRisk(const double riskMoney, const double lossPerLot, const double notionalPerLot, const double maxNotional,
                   const double vmin, const double vmax, const double step)
  {
   if(!IsNum(riskMoney) || !IsNum(lossPerLot) || !IsNum(notionalPerLot) || !IsNum(maxNotional)) return 0;
   if(riskMoney <= 0 || lossPerLot <= 0 || notionalPerLot <= 0 || maxNotional <= 0 || vmin <= 0 || vmax < vmin || step <= 0) return 0;
   double v = FloorToStep(MathMin(MathMin(riskMoney / lossPerLot, maxNotional / notionalPerLot), vmax), step);
   return v + 1e-9 < vmin ? 0 : v;
  }

bool CrossedUp(const double fast1, const double slow1, const double fast2, const double slow2)
  { return fast1 > slow1 && fast2 <= slow2; }

// Account-level loss limits and trade intent. Survives restarts through Pack/Unpack.
struct Guard
  {
   double   peak;       // highest equity, restated for deposits/withdrawals
   double   dayBase;    // equity at the first look of the broker day, restated likewise
   long     day;        // broker day number
   bool     dayBlocked; // daily limit was touched; stays set until the next day even if equity recovers
   bool     halted;     // drawdown halt; only deleting the state file clears it
   bool     exiting;    // a close was decided; stays set until no position is left
   long     doneBar;    // H1 bar whose signal has been decided; written BEFORE an order is sent
   ulong    lastDeal;   // newest deal already accounted for
   double   balance;    // balance after lastDeal
   double   stop;       // stop price intended for the current trade
   double   credit;     // broker credit included in equity after lastDeal
   void Start(const double equity, const double bal, const long today, const ulong deal, const double cr)
     { peak = equity; dayBase = equity; day = today; dayBlocked = false; halted = false; exiting = false; doneBar = 0; lastDeal = deal; balance = bal; stop = 0; credit = cr; }
   // A deposit or withdrawal is not profit or loss: scale the reference points as equity scaled at that moment. `before` is equity just before it.
   void Flow(const double before, const double flow)
     {
      if(flow == 0) return;
      double after = before + flow;
      if(before <= 0 || after <= 0) { peak = MathMax(after, 0); dayBase = peak; return; }
      peak *= after / before; dayBase *= after / before;
     }
   void Mark(const double equity, const long today, const double dayLimit)
     {
      if(today > day) { day = today; dayBase = equity; dayBlocked = false; }
      if(equity > peak) peak = equity;
      if(DayLoss(equity) >= dayLimit) dayBlocked = true;
     }
   double Drawdown(const double equity) const { return peak > 0 ? 1 - equity / peak : 1; }
   double DayLoss(const double equity)  const { return dayBase > 0 ? 1 - equity / dayBase : 1; }
   string Body() const
     {
      return StringFormat("v2|%.8f|%.8f|%I64d|%d|%d|%d|%I64d|%I64u|%.8f|%.8f|%.8f", peak, dayBase, day, (int)dayBlocked, (int)halted, (int)exiting, doneBar, lastDeal, balance, stop, credit);
     }
   static uint Sum(const string s)
     { uint h = 2166136261; for(int i = 0; i < StringLen(s); i++) { h ^= (uint)StringGetCharacter(s, i); h *= 16777619; } return h; }
   string Pack() const { string b = Body(); return b + "|" + (string)Sum(b); }
   bool Unpack(const string s)
     {
      string p[]; if(StringSplit(s, '|', p) != 13 || p[0] != "v2") return false;
      int cut = StringLen(s) - StringLen(p[12]) - 1;
      if((string)Sum(StringSubstr(s, 0, cut)) != p[12]) return false;
      peak = StringToDouble(p[1]); dayBase = StringToDouble(p[2]); day = StringToInteger(p[3]); dayBlocked = p[4] != "0"; halted = p[5] != "0"; exiting = p[6] != "0";
      doneBar = StringToInteger(p[7]); lastDeal = (ulong)StringToInteger(p[8]); balance = StringToDouble(p[9]); stop = StringToDouble(p[10]); credit = StringToDouble(p[11]);
      return IsNum(peak) && IsNum(dayBase) && peak > 0 && dayBase > 0;
     }
  };
