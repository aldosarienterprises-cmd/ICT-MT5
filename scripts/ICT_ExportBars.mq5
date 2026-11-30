// P3: exports broker M1 bars (server time, OHLC, tick volume, spread in points) to MQL5/Files so the
// research backtest (tests/cpp/backtest_research.cpp) can run on IC Markets' own feed and spreads.
// Read-only: sends no orders. Format per line: YYYY.MM.DD HH:MM,open,high,low,close,tickvol,spread
#property copyright "Malibongwe Ndhlovu"
#property version   "1.00"
#property script_show_inputs

input string   InpSymbol = "XAUUSD";
input datetime InpFrom   = D'2024.01.01 00:00';
input datetime InpTo     = D'2030.01.01 00:00';

void OnStart()
  {
   MqlRates r[];
   ArraySetAsSeries(r,false);
   const int n=CopyRates(InpSymbol,PERIOD_M1,InpFrom,InpTo,r);
   if(n<=0) { Print("[ICT_EXPORT] no bars (err ",GetLastError(),"). Scroll the M1 chart back / wait for history download."); return; }
   string server=AccountInfoString(ACCOUNT_SERVER); StringReplace(server," ","_");
   const string name="ICT_bars_"+InpSymbol+"_M1_"+server+".csv";
   const int h=FileOpen(name,FILE_WRITE|FILE_TXT|FILE_ANSI);
   if(h==INVALID_HANDLE) { Print("[ICT_EXPORT] cannot open ",name," err=",GetLastError()); return; }
   const int d=(int)SymbolInfoInteger(InpSymbol,SYMBOL_DIGITS);
   for(int i=0;i<n;i++)
      FileWriteString(h,TimeToString(r[i].time,TIME_DATE|TIME_MINUTES)+","+DoubleToString(r[i].open,d)+","+DoubleToString(r[i].high,d)+","+
                      DoubleToString(r[i].low,d)+","+DoubleToString(r[i].close,d)+","+IntegerToString(r[i].tick_volume)+","+IntegerToString(r[i].spread)+"\n");
   FileClose(h);
   Print("[ICT_EXPORT] ",n," M1 bars ",TimeToString(r[0].time)," .. ",TimeToString(r[n-1].time)," -> MQL5/Files/",name);
  }
