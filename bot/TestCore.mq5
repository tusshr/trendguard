// Run on any chart. Prints PASS/FAIL per check to the Experts log and to MQL5/Files/TestCore.txt.
#property script_show_inputs false
#include "Core.mqh"
int bad = 0, total = 0, fh = INVALID_HANDLE;
void Check(const string name, const bool ok)
  { total++; if(!ok) bad++; string s = (ok ? "PASS " : "FAIL ") + name; Print(s); if(fh != INVALID_HANDLE) FileWriteString(fh, s + "\r\n"); }
bool Eq(const double a, const double b) { return MathAbs(a - b) < 1e-6; }
void OnStart()
  {
   fh = FileOpen("TestCore.txt", FILE_WRITE | FILE_TXT | FILE_ANSI);
   double nan = MathSqrt(-1.0);
   // gold: 1 lot = 100 oz at 3700, stop 64 away -> loss 6400/lot
   Check("10k at 0.25% skips (needs 25.6k)", LotsForRisk(25, 6400, 370000, 20000, .01, 200, .01) == 0);
   Check("25.6k takes exactly 0.01", Eq(LotsForRisk(64, 6400, 370000, 51200, .01, 200, .01), .01));
   Check("one cent short skips", LotsForRisk(63.99, 6400, 370000, 51200, .01, 200, .01) == 0);
   Check("rounds down, never up", Eq(LotsForRisk(127.9, 6400, 370000, 1e6, .01, 200, .01), .01));
   Check("cent account: 300 USD = 30000 USC trades", Eq(LotsForRisk(75, 6400, 370000, 60000, .01, 200, .01), .01));
   Check("notional cap binds", Eq(LotsForRisk(1000, 100, 370000, 74000, .01, 200, .01), .2));
   Check("max volume binds", Eq(LotsForRisk(1e9, 6400, 370000, 1e12, .01, 200, .01), 200));
   Check("odd step 0.03", Eq(LotsForRisk(6400 * .1, 6400, 1, 1e9, .03, 10, .03), .09));
   Check("float edge 0.29/0.01", Eq(FloorToStep(.29, .01), .29));
   Check("zero loss skips", LotsForRisk(100, 0, 370000, 1e6, .01, 200, .01) == 0);
   Check("negative loss skips", LotsForRisk(100, -5, 370000, 1e6, .01, 200, .01) == 0);
   Check("NaN skips", LotsForRisk(nan, 6400, 370000, 1e6, .01, 200, .01) == 0 && LotsForRisk(100, nan, 370000, 1e6, .01, 200, .01) == 0);
   MathSrand(7); bool ok = true;
   for(int i = 0; i < 200000; i++)
     {
      double risk = MathRand() * .1, loss = 1 + MathRand(), no = 1 + MathRand() * 10.0, cap = MathRand() * 10.0, st = (1 + MathRand() % 5) * .01;
      double v = LotsForRisk(risk, loss, no, cap, st, 50, st);
      if(v != 0 && (v < st - 1e-9 || v > 50 + 1e-9 || v * loss > risk * (1 + 1e-6) + 1e-6 * loss || v * no > cap * (1 + 1e-6) + 1e-6 * no)) ok = false;
     }
   Check("200k random sizes never exceed risk or notional", ok);
   Check("cross up", CrossedUp(2, 1, 1, 1)); Check("already up is not a cross", !CrossedUp(2, 1, 2, 1)); Check("equal now is not a cross", !CrossedUp(1, 1, 0, 1));
   Guard g; g.Start(1000, 1000, 5, 9, 0);
   g.Mark(1100, 5, .02); Check("peak follows equity", Eq(g.peak, 1100)); Check("drawdown", Eq(g.Drawdown(990), .1)); Check("day loss vs day start", Eq(g.DayLoss(980), .02));
   double dd = g.Drawdown(1045); g.Flow(1045, -500); Check("withdrawal keeps drawdown", Eq(g.Drawdown(545), dd));
   g.Flow(545, 4905); Check("deposit keeps drawdown", Eq(g.Drawdown(5450), dd)); Check("deposit cannot hide a loss", g.Drawdown(5000) > dd);
   g.Flow(5450, -5450); g.Flow(0, 800); Check("empty then refunded restarts cleanly", Eq(g.Drawdown(800), 0));
   g.Start(1000, 1000, 5, 9, 0); g.Mark(900, 6, .02); Check("new day resets day base, not peak", Eq(g.DayLoss(900), 0) && Eq(g.Drawdown(900), .1));
   g.Mark(950, 5, .02); Check("clock going back does not reset the day", g.day == 6);
   g.Start(1000, 1000, 5, 9, 0); g.Mark(975, 5, .02); g.Mark(995, 5, .02); Check("daily block survives a recovery", g.dayBlocked); g.Mark(995, 6, .02); Check("daily block clears next day", !g.dayBlocked);
   g.Start(1000, 1000, 5, 9, 0); g.Flow(1000, 9000); Check("deposit then 1% loss is not a halt", Eq(g.Drawdown(9900), .01));
   g.Start(10000, 10000, 5, 9, 0); g.Flow(10000, -9000); Check("withdrawal then 9.5% loss is not hidden", Eq(g.Drawdown(905), .095));
   g.halted = true; g.exiting = true; g.stop = 3651.25; g.doneBar = 1797345600; g.lastDeal = 9007199254740993; Guard r; ZeroMemory(r);
   Check("state round trip", r.Unpack(g.Pack()) && r.halted && r.exiting && Eq(r.stop, g.stop) && r.doneBar == g.doneBar && r.lastDeal == g.lastDeal && Eq(r.peak, g.peak));
   string s = g.Pack(); string t = s; StringReplace(t, "|1|1|", "|0|1|"); Check("edited state rejected", t != s && !r.Unpack(t));
   Check("truncated state rejected", !r.Unpack(StringSubstr(s, 0, StringLen(s) - 4))); Check("empty state rejected", !r.Unpack(""));
   string e = StringFormat("RESULT %d checks, %d failed", total, bad); Print(e); if(fh != INVALID_HANDLE) { FileWriteString(fh, e + "\r\n"); FileClose(fh); }
  }
