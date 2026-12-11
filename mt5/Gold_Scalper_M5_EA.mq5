//+------------------------------------------------------------------+
//| Gold Scalper M5  -  H1 trend · M5 pullback to EMA20 · 1.5R / 60m  |
//| Bias   : H1 close vs EMA50 and EMA20 vs EMA50 (both must agree)   |
//| Entry  : on each closed M5 bar, in the H1 direction:              |
//|          - one of the last InpPullbackBars bars touched the M5    |
//|            EMA20 (buy: low <= EMA20 + tolerance; sell: high >=)   |
//|          - the closed bar is a strong candle back in the trend's  |
//|            direction (body >= InpMinBody of its range) and closes |
//|            on the trend side of the EMA20                          |
//| Stop   : beyond the pullback extreme + InpStopBufATR x ATR(M5);   |
//|          floor InpMinStopATR x ATR; skip if wider than InpMaxStop |
//|          USD (price distance; at 0.01 lot $1 move = $1)           |
//| Exit   : TP at InpTargetR x risk; time stop InpMaxMinutes          |
//| Size   : fixed InpLots. Up to InpMaxOpen open, InpMaxPerDay new    |
//|          trades per broker day (0 = no limit). No daily loss cap.  |
//| Own magic; NOT part of the shared Gold EA daily cap.               |
//| Tester: one SCALP| journal line per closed trade.                 |
//+------------------------------------------------------------------+
#property copyright "Gold Desk"
#property version   "0.100"  // 0.10: first research build (tester)
#include <Trade/Trade.mqh>

input double InpLots          = 0.01;   // Fixed lot size
input int    InpEmaFastH1     = 20;     // H1 trend: fast EMA
input int    InpEmaSlowH1     = 50;     // H1 trend: slow EMA
input bool   InpUseH4         = false;  // Also require the H4 trend (same EMA rule) to agree
input int    InpEmaM5         = 20;     // M5 pullback EMA
input int    InpPullbackBars  = 3;      // A bar touching the EMA within the last N closed bars
input double InpTouchTolATR   = 0.10;   // Touch tolerance (x ATR M5)
input double InpMinBody       = 0.50;   // Trigger candle: body / range
input double InpStopBufATR    = 0.20;   // Stop buffer beyond the pullback extreme (x ATR M5)
input double InpMinStopATR    = 0.50;   // Minimum stop distance (x ATR M5)
input double InpMinStopUSD    = 0.0;    // Minimum stop distance (price, USD; 0 = off)
input double InpMaxStopUSD    = 10.0;   // Skip if the stop is further than this (price, USD)
input double InpTargetR       = 1.5;    // Take profit (x risk)
input int    InpMaxMinutes    = 60;     // Time stop (minutes)
input int    InpMaxOpen       = 10;     // Max open positions (this EA)
input int    InpMaxPerDay     = 10;     // Max new trades per broker day (0 = no limit)
input double InpMaxSpreadUSD  = 0.50;   // Skip if the spread is wider than this
input int    InpServerGMT     = 2;      // Broker server time = GMT + ?
input int    InpWin1Start     = 1000;   // Window 1 start (EAT, HHMM) - London
input int    InpWin1End       = 1400;   // Window 1 end   (EAT, HHMM)
input int    InpWin2Start     = 1530;   // Window 2 start (EAT, HHMM) - New York
input int    InpWin2End       = 2000;   // Window 2 end   (EAT, HHMM)
input long   InpMagic         = 260130; // Magic number (separate from the swing EAs)

CTrade trade;
int hFastH1, hSlowH1, hEmaM5, hAtrM5, hFastH4, hSlowH4;
datetime lastBar = 0;

int    HHMM(const int v) { return (v / 100) * 60 + (v % 100); }
int    EatMin(const datetime srv) { MqlDateTime s; TimeToStruct(srv - InpServerGMT * 3600 + 3 * 3600, s); return s.hour * 60 + s.min; }
double Buf(const int h, const int sh) { double b[]; if(CopyBuffer(h, 0, sh, 1, b) != 1) return EMPTY_VALUE; return b[0]; }

int OnInit()
{
   hFastH1 = iMA(_Symbol, PERIOD_H1, InpEmaFastH1, 0, MODE_EMA, PRICE_CLOSE);
   hSlowH1 = iMA(_Symbol, PERIOD_H1, InpEmaSlowH1, 0, MODE_EMA, PRICE_CLOSE);
   hEmaM5  = iMA(_Symbol, PERIOD_M5, InpEmaM5, 0, MODE_EMA, PRICE_CLOSE);
   hAtrM5  = iATR(_Symbol, PERIOD_M5, 14);
   hFastH4 = iMA(_Symbol, PERIOD_H4, InpEmaFastH1, 0, MODE_EMA, PRICE_CLOSE);
   hSlowH4 = iMA(_Symbol, PERIOD_H4, InpEmaSlowH1, 0, MODE_EMA, PRICE_CLOSE);
   if(hFastH1 == INVALID_HANDLE || hSlowH1 == INVALID_HANDLE || hEmaM5 == INVALID_HANDLE || hAtrM5 == INVALID_HANDLE)
   { Print("Scalper: indicator handle error"); return INIT_FAILED; }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   PrintFormat("Gold Scalper v0.10: lots %.2f, H1 EMA %d/%d, M5 EMA %d, max stop $%.2f, TP %.1fR, time stop %d min, max open %d, max/day %d",
               InpLots, InpEmaFastH1, InpEmaSlowH1, InpEmaM5, InpMaxStopUSD, InpTargetR, InpMaxMinutes, InpMaxOpen, InpMaxPerDay);
   return INIT_SUCCEEDED;
}

int CountOpen()
{
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i); if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagic) c++;
   }
   return c;
}

int TradesToday()
{
   datetime d0 = iTime(_Symbol, PERIOD_D1, 0);
   if(!HistorySelect(d0, TimeCurrent() + 60)) return 0;
   int c = 0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong dl = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(dl, DEAL_MAGIC) != InpMagic || HistoryDealGetString(dl, DEAL_SYMBOL) != _Symbol) continue;
      if(HistoryDealGetInteger(dl, DEAL_ENTRY) == DEAL_ENTRY_IN) c++;
   }
   return c;
}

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

   // H1 bias from the last closed H1 bar
   double hc = iClose(_Symbol, PERIOD_H1, 1), hf = Buf(hFastH1, 1), hs = Buf(hSlowH1, 1);
   if(hf == EMPTY_VALUE || hs == EMPTY_VALUE) return;
   int bias = (hc > hs && hf > hs) ? 1 : (hc < hs && hf < hs) ? -1 : 0;
   if(bias == 0) return;
   if(InpUseH4)
   {
      double c4 = iClose(_Symbol, PERIOD_H4, 1), f4 = Buf(hFastH4, 1), s4 = Buf(hSlowH4, 1);
      if(f4 == EMPTY_VALUE || s4 == EMPTY_VALUE) return;
      int b4 = (c4 > s4 && f4 > s4) ? 1 : (c4 < s4 && f4 < s4) ? -1 : 0;
      if(b4 != bias) return;
   }

   datetime b1 = iTime(_Symbol, PERIOD_M5, 1);
   int m = EatMin(b1);
   bool inWin = (m >= HHMM(InpWin1Start) && m < HHMM(InpWin1End)) || (m >= HHMM(InpWin2Start) && m < HHMM(InpWin2End));
   if(!inWin) return;
   if(CountOpen() >= InpMaxOpen) return;
   if(InpMaxPerDay > 0 && TradesToday() >= InpMaxPerDay) return;

   double atr = Buf(hAtrM5, 1); if(atr == EMPTY_VALUE || atr <= 0) return;
   double o1 = iOpen(_Symbol, PERIOD_M5, 1), c1 = iClose(_Symbol, PERIOD_M5, 1);
   double h1 = iHigh(_Symbol, PERIOD_M5, 1), l1 = iLow(_Symbol, PERIOD_M5, 1);
   double rng = h1 - l1; if(rng <= 0) return;
   double ema1 = Buf(hEmaM5, 1); if(ema1 == EMPTY_VALUE) return;

   // trigger candle: strong, in the trend direction, closing on the trend side of the EMA
   if(MathAbs(c1 - o1) / rng < InpMinBody) return;
   if(bias == 1 && !(c1 > o1 && c1 > ema1)) return;
   if(bias == -1 && !(c1 < o1 && c1 < ema1)) return;

   // pullback: a recent bar touched the EMA; extreme = lowest low / highest high of those bars
   bool touched = false; double ext = bias == 1 ? DBL_MAX : 0;
   for(int k = 1; k <= InpPullbackBars; k++)
   {
      double e = Buf(hEmaM5, k); if(e == EMPTY_VALUE) return;
      double hk = iHigh(_Symbol, PERIOD_M5, k), lk = iLow(_Symbol, PERIOD_M5, k);
      if(bias == 1) { if(lk <= e + InpTouchTolATR * atr) touched = true; ext = MathMin(ext, lk); }
      else          { if(hk >= e - InpTouchTolATR * atr) touched = true; ext = MathMax(ext, hk); }
   }
   if(!touched) return;

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask - bid > InpMaxSpreadUSD) return;
   double px = bias == 1 ? ask : bid;
   double sl = bias == 1 ? ext - InpStopBufATR * atr : ext + InpStopBufATR * atr;
   double d = MathAbs(px - sl);
   d = MathMax(d, InpMinStopATR * atr);
   d = MathMax(d, InpMinStopUSD);
   if(d > InpMaxStopUSD) return;
   sl = NormalizeDouble(px - bias * d, _Digits);
   double tp = NormalizeDouble(px + bias * InpTargetR * d, _Digits);
   string cmt = "SC R=" + DoubleToString(d * InpLots * 100.0, 2);
   bool ok = bias == 1 ? trade.Buy(InpLots, _Symbol, 0, sl, tp, cmt) : trade.Sell(InpLots, _Symbol, 0, sl, tp, cmt);
   if(!ok) PrintFormat("Scalper order failed: %d %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
}

//--- tester: one journal line per closed trade (R, hold time, best/worst move)
void OnTradeTransaction(const MqlTradeTransaction &tr, const MqlTradeRequest &rq, const MqlTradeResult &rs)
{
   if(!MQLInfoInteger(MQL_TESTER)) return;
   if(tr.type != TRADE_TRANSACTION_DEAL_ADD || !HistoryDealSelect(tr.deal)) return;
   if(HistoryDealGetInteger(tr.deal, DEAL_MAGIC) != InpMagic || HistoryDealGetInteger(tr.deal, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;
   ulong pid = (ulong)HistoryDealGetInteger(tr.deal, DEAL_POSITION_ID);
   double pnl = HistoryDealGetDouble(tr.deal, DEAL_PROFIT) + HistoryDealGetDouble(tr.deal, DEAL_COMMISSION) + HistoryDealGetDouble(tr.deal, DEAL_SWAP);
   datetime tout = (datetime)HistoryDealGetInteger(tr.deal, DEAL_TIME);
   long reason = HistoryDealGetInteger(tr.deal, DEAL_REASON);
   double risk = 0; datetime tin = 0; long typ = 0;
   if(HistorySelectByPosition(pid))
      for(int i = 0; i < HistoryDealsTotal(); i++)
      {
         ulong dl = HistoryDealGetTicket(i);
         if(HistoryDealGetInteger(dl, DEAL_ENTRY) != DEAL_ENTRY_IN) continue;
         string c = HistoryDealGetString(dl, DEAL_COMMENT); int p = StringFind(c, "R=");
         if(p >= 0) risk = StringToDouble(StringSubstr(c, p + 2));
         tin = (datetime)HistoryDealGetInteger(dl, DEAL_TIME); typ = HistoryDealGetInteger(dl, DEAL_TYPE);
      }
   string why = reason == DEAL_REASON_SL ? "SL" : reason == DEAL_REASON_TP ? "TP" : "Time";
   PrintFormat("SCALP|%s|%s|%.2f|%.2f|%s|%d", TimeToString(tin), typ == DEAL_TYPE_BUY ? "BUY" : "SELL", pnl, risk, why, (int)((tout - tin) / 60));
}

void OnDeinit(const int reason) {}
//+------------------------------------------------------------------+
