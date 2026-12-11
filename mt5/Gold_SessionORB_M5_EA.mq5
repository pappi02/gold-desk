//+------------------------------------------------------------------+
//| Gold Session-Open Breakout (M5)                                   |
//| Range  : high/low of the first InpRangeMin minutes after each     |
//|          session open (server time: London 10:00, NY 16:30 -      |
//|          the MetaQuotes server shifts with DST like both cities)  |
//| Entry  : first closed M5 bar beyond the range (in the H1 trend    |
//|          direction unless InpUseBias = false), within             |
//|          InpEntryWindowMin of the open. One trade per session.    |
//| Stop   : other side of the range + InpBufATR x ATR(M5);           |
//|          skip if wider than InpMaxStopUSD                          |
//| Exit   : TP InpTargetR x risk; time stop InpMaxMinutes             |
//| Size   : fixed InpLots. Own magic, not in the shared Gold cap.     |
//| Tester: one ORB| journal line per closed trade.                    |
//+------------------------------------------------------------------+
#property copyright "Gold Desk"
#property version   "0.100"  // 0.10: research build (tester)
#include <Trade/Trade.mqh>

input double InpLots           = 0.01;   // Fixed lot size
input string InpOpens          = "10:00,16:30"; // Session opens (server time, HH:MM, comma separated)
input int    InpRangeMin       = 15;     // Opening-range length (minutes, multiple of 5)
input int    InpEntryWindowMin = 120;    // Entries allowed until this many minutes after the open
input bool   InpUseBias        = true;   // Only trade in the H1 trend direction
input int    InpEmaFastH1      = 20;     // H1 trend: fast EMA
input int    InpEmaSlowH1      = 50;     // H1 trend: slow EMA
input double InpBufATR         = 0.10;   // Stop buffer beyond the range (x ATR M5)
input double InpMaxStopUSD     = 10.0;   // Skip if the stop is further than this (price, USD)
input double InpTargetR        = 1.5;    // Take profit (x risk)
input int    InpMaxMinutes     = 120;    // Time stop (minutes)
input double InpMaxSpreadUSD   = 0.50;   // Skip if the spread is wider than this
input long   InpMagic          = 260131; // Magic number

CTrade trade;
int hFast, hSlow, hAtr;
datetime lastBar = 0;
int opens[]; int nOpens = 0;
long doneKey[];   // session keys already traded or expired

int OnInit()
{
   hFast = iMA(_Symbol, PERIOD_H1, InpEmaFastH1, 0, MODE_EMA, PRICE_CLOSE);
   hSlow = iMA(_Symbol, PERIOD_H1, InpEmaSlowH1, 0, MODE_EMA, PRICE_CLOSE);
   hAtr  = iATR(_Symbol, PERIOD_M5, 14);
   if(hFast == INVALID_HANDLE || hSlow == INVALID_HANDLE || hAtr == INVALID_HANDLE) return INIT_FAILED;
   string parts[]; int n = StringSplit(InpOpens, ',', parts); ArrayResize(opens, n);
   for(int i = 0; i < n; i++)
   {
      string hm[]; if(StringSplit(parts[i], ':', hm) != 2) return INIT_PARAMETERS_INCORRECT;
      opens[i] = (int)StringToInteger(hm[0]) * 60 + (int)StringToInteger(hm[1]);
   }
   nOpens = n;
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   PrintFormat("Gold ORB v0.10: opens %s, range %d min, window %d min, bias %s, max stop $%.2f, TP %.1fR, time stop %d min",
               InpOpens, InpRangeMin, InpEntryWindowMin, InpUseBias ? "H1" : "off", InpMaxStopUSD, InpTargetR, InpMaxMinutes);
   return INIT_SUCCEEDED;
}

double Buf(const int h, const int sh) { double b[]; if(CopyBuffer(h, 0, sh, 1, b) != 1) return EMPTY_VALUE; return b[0]; }
bool   Done(const long k) { for(int i = 0; i < ArraySize(doneKey); i++) if(doneKey[i] == k) return true; return false; }
void   MarkDone(const long k) { int n = ArraySize(doneKey); ArrayResize(doneKey, n + 1); doneKey[n] = k; }

void TimeStops()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i); if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME) >= InpMaxMinutes * 60) trade.PositionClose(tk);
   }
}

void OnTick()
{
   TimeStops();
   datetime t0 = iTime(_Symbol, PERIOD_M5, 0);
   if(t0 == 0 || t0 == lastBar) return;
   lastBar = t0;

   datetime b1 = iTime(_Symbol, PERIOD_M5, 1);          // the bar that just closed
   datetime day = b1 - (b1 % 86400);
   int minOfDay = (int)((b1 - day) / 60);
   for(int s = 0; s < nOpens; s++)
   {
      int o = opens[s];
      long key = (long)(day / 86400) * 10 + s;
      if(Done(key)) continue;
      int sinceOpen = minOfDay - o;                      // minutes from the open to the closed bar's start
      if(sinceOpen < InpRangeMin) continue;              // range still forming (or before the open)
      if(sinceOpen >= InpEntryWindowMin) { MarkDone(key); continue; }

      // opening range from the M5 bars [open, open + range)
      datetime rs = day + o * 60, re = rs + InpRangeMin * 60;
      MqlRates r[]; int n = CopyRates(_Symbol, PERIOD_M5, rs, re - 1, r);
      if(n < InpRangeMin / 5) { MarkDone(key); continue; }   // missing bars (holiday) - skip the session
      double hi = r[0].high, lo = r[0].low;
      for(int i = 1; i < n; i++) { hi = MathMax(hi, r[i].high); lo = MathMin(lo, r[i].low); }

      double c1 = iClose(_Symbol, PERIOD_M5, 1);
      int dir = c1 > hi ? 1 : c1 < lo ? -1 : 0;
      if(dir == 0) continue;
      MarkDone(key);                                     // first break decides the session, traded or not

      if(InpUseBias)
      {
         double hc = iClose(_Symbol, PERIOD_H1, 1), hf = Buf(hFast, 1), hsl = Buf(hSlow, 1);
         if(hf == EMPTY_VALUE || hsl == EMPTY_VALUE) continue;
         int bias = (hc > hsl && hf > hsl) ? 1 : (hc < hsl && hf < hsl) ? -1 : 0;
         if(bias != dir) continue;
      }
      double atr = Buf(hAtr, 1); if(atr == EMPTY_VALUE) continue;
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(ask - bid > InpMaxSpreadUSD) continue;
      double px = dir == 1 ? ask : bid;
      double sl = dir == 1 ? lo - InpBufATR * atr : hi + InpBufATR * atr;
      double d = MathAbs(px - sl);
      if(d > InpMaxStopUSD || d <= 0) continue;
      double tp = NormalizeDouble(px + dir * InpTargetR * d, _Digits);
      sl = NormalizeDouble(sl, _Digits);
      string cmt = "ORB" + IntegerToString(s) + " R=" + DoubleToString(d * InpLots * 100.0, 2);
      bool ok = dir == 1 ? trade.Buy(InpLots, _Symbol, 0, sl, tp, cmt) : trade.Sell(InpLots, _Symbol, 0, sl, tp, cmt);
      if(!ok) PrintFormat("ORB order failed: %d %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}

void OnTradeTransaction(const MqlTradeTransaction &tr, const MqlTradeRequest &rq, const MqlTradeResult &rs)
{
   if(!MQLInfoInteger(MQL_TESTER)) return;
   if(tr.type != TRADE_TRANSACTION_DEAL_ADD || !HistoryDealSelect(tr.deal)) return;
   if(HistoryDealGetInteger(tr.deal, DEAL_MAGIC) != InpMagic || HistoryDealGetInteger(tr.deal, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;
   ulong pid = (ulong)HistoryDealGetInteger(tr.deal, DEAL_POSITION_ID);
   double pnl = HistoryDealGetDouble(tr.deal, DEAL_PROFIT) + HistoryDealGetDouble(tr.deal, DEAL_COMMISSION) + HistoryDealGetDouble(tr.deal, DEAL_SWAP);
   datetime tout = (datetime)HistoryDealGetInteger(tr.deal, DEAL_TIME);
   long reason = HistoryDealGetInteger(tr.deal, DEAL_REASON);
   double risk = 0; datetime tin = 0; long typ = 0; string ses = "?";
   if(HistorySelectByPosition(pid))
      for(int i = 0; i < HistoryDealsTotal(); i++)
      {
         ulong dl = HistoryDealGetTicket(i);
         if(HistoryDealGetInteger(dl, DEAL_ENTRY) != DEAL_ENTRY_IN) continue;
         string c = HistoryDealGetString(dl, DEAL_COMMENT); int p = StringFind(c, "R=");
         if(p >= 0) risk = StringToDouble(StringSubstr(c, p + 2));
         ses = StringSubstr(c, 3, 1);
         tin = (datetime)HistoryDealGetInteger(dl, DEAL_TIME); typ = HistoryDealGetInteger(dl, DEAL_TYPE);
      }
   string why = reason == DEAL_REASON_SL ? "SL" : reason == DEAL_REASON_TP ? "TP" : "Time";
   PrintFormat("ORB|%s|%s|%.2f|%.2f|%s|%d|%s", TimeToString(tin), typ == DEAL_TYPE_BUY ? "BUY" : "SELL", pnl, risk, why, (int)((tout - tin) / 60), ses);
}
//+------------------------------------------------------------------+
