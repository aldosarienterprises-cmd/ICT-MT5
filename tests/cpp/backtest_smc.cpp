// P2 real-data backtest of the EA's decision engine.
//
// Compiles the SAME pure code the EA compiles:
//   Include/ICT_SignalGenerator.mqh  -> SMC_Evaluate (sweep -> MSS -> OB retest, H1/M15, sessions)
//   Include/ICT_PositionSizer.mqh    -> 1% sizing incl. spread, slippage, commission
// and replays the EA's execution + safety rules bar by bar on genuine historical M1 data.
//
// Data: HistData.com XAUUSD M1 (BID), timestamps = New York local time (DST-aware; verified
// against Yahoo GC=F UTC data). Server clock modelled as IC Markets: server = NY + 7h.
//
// Execution model (conservative):
//   - decision on the close of M5 bar j; market entry at the OPEN of M5 bar j+1
//   - buy fills at ask+slip (ask = bid+spread); sell at bid-slip
//   - SL/TP walked on M1 bars; if one M1 bar touches both, SL is assumed first
//   - stop fills: slip adverse; gaps through SL fill at the gap open; TP = limit (no slip)
//   - commission per lot per side on entry and exit
//   - EA rules: equilibrium + max-stop recheck at the executable price, TP = RR x real stop,
//     one position at a time, one order per setup, <=3 trades/server day, daily cap 2% of
//     start-of-day equity (incl. floating loss of the open trade at each M1 close), RiskManager
//     5-consecutive-loss halt (resets daily). Swap is ignored (positions are short-lived).
//
// Usage: backtest_smc <out_prefix> <label> <variant> <csv> [<csv> ...]
//   variant: default | london | nofvg | nocost | lowcost | h1only | h1only_london
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <map>
#include <algorithm>
#include "mql5_shim.h"
#include "../../Include/ICT_SignalGenerator.mqh"
#include "../../Include/ICT_PositionSizer.mqh"

typedef std::vector<MqlRates> Bars;

static bool LoadHistData(const char *path, Bars &m1){
  FILE *f=std::fopen(path,"r"); if(!f){ std::fprintf(stderr,"cannot open %s\n",path); return false; }
  char line[256]; size_t before=m1.size();
  while(std::fgets(line,sizeof line,f)){
    int Y,Mo,D,h,mi,se; double o,hi,lo,c; long v;
    if(std::sscanf(line,"%4d%2d%2d %2d%2d%2d;%lf;%lf;%lf;%lf;%ld",&Y,&Mo,&D,&h,&mi,&se,&o,&hi,&lo,&c,&v)!=11) continue;
    MqlRates r; long ny=ICT_DaysFromCivil(Y,Mo,D)*86400L+h*3600L+mi*60L+se;
    r.time=ny+7*3600;                 // IC Markets server clock = NY + 7h
    r.open=o; r.high=hi; r.low=lo; r.close=c; r.tick_volume=1; r.spread=0; r.real_volume=0;
    m1.push_back(r);
  }
  std::fclose(f);
  std::fprintf(stderr,"loaded %zu M1 bars from %s\n",m1.size()-before,path);
  return true;
}

static Bars Aggregate(const Bars &m1,long period){
  Bars out;
  for(const MqlRates &b:m1){
    long t=ICT_FloorDiv(b.time,period)*period;
    if(out.empty() || out.back().time!=t){ MqlRates r=b; r.time=t; out.push_back(r); }
    else { MqlRates &r=out.back(); r.high=std::max(r.high,b.high); r.low=std::min(r.low,b.low); r.close=b.close; r.tick_volume++; }
  }
  return out;
}

struct Trade {
  long setupId, entryTime, exitTime; int dir, session; double entry, sl, tp, lots, exit, riskMoney, pnl, r, equityAfter; std::string exitWhy;
};

static const char* SessName(int s){ return s==SESSION_LONDON?"LONDON":s==SESSION_NY_OPEN?"NY_OPEN":s==SESSION_NY_CLOSE?"NY_CLOSE":"NONE"; }
static std::string NYStr(long server){ long ny=server-7*3600; long d=ICT_FloorDiv(ny,86400); long s=ny-d*86400;
  // civil from days
  long z=d+719468, era=(z>=0?z:z-146096)/146097, doe=z-era*146097, yoe=(doe-doe/1460+doe/36524-doe/146096)/365, y=yoe+era*400, doy=doe-(365*yoe+yoe/4-yoe/100), mp=(5*doy+2)/153, dd=doy-(153*mp+2)/5+1, mm=mp<10?mp+3:mp-9; if(mm<=2) y++;
  char b[32]; std::snprintf(b,sizeof b,"%04ld-%02ld-%02ld %02ld:%02ld",y,mm,dd,s/3600,(s/60)%60); return b; }

int main(int argc,char **argv){
  if(argc<5){ std::fprintf(stderr,"usage: %s out_prefix label variant csv...\n",argv[0]); return 2; }
  const std::string outPrefix=argv[1], label=argv[2], variant=argv[3];
  Bars m1; for(int i=4;i<argc;i++) if(!LoadHistData(argv[i],m1)) return 2;
  std::sort(m1.begin(),m1.end(),[](const MqlRates&a,const MqlRates&b){return a.time<b.time;});
  Bars m5=Aggregate(m1,300), m15=Aggregate(m1,900), h1=Aggregate(m1,3600);

  // ---- EA defaults (Experts/ICT_EA.mq5) ----
  SSMCParams p; SMC_DefaultParams(p);
  double spread=0.25, slip=0.30, comm=3.50;             // IC Markets Raw assumptions; slip = InpSlippagePoints 30
  if(variant=="london") p.sessionMask|=KZ_MASK_LONDON;
  else if(variant=="nofvg") p.requireFVG=false;
  else if(variant=="nocost"){ spread=0.0; slip=0.0; comm=0.0; }
  else if(variant=="lowcost"){ spread=0.15; slip=0.05; }
  else if(variant=="h1only") p.requireM15=false;
  else if(variant=="h1only_london"){ p.requireM15=false; p.sessionMask|=KZ_MASK_LONDON; }
  else if(variant!="default"){ std::fprintf(stderr,"unknown variant\n"); return 2; }
  const double maxSpreadPts=50, riskPct=1.0, dailyCapPct=2.0; const int maxTradesDay=3, maxConsecLoss=5;
  SSizerSpec spec; spec.tickSize=0.01; spec.tickValueLoss=1.0; spec.contractSize=100; spec.point=0.01;
  spec.volMin=0.01; spec.volMax=100; spec.volStep=0.01; spec.volLimit=0; spec.stopsLevelPoints=0; spec.sameCurrency=true;

  const int W=p.poolLookback+p.mssWindow+p.entryExpiry+p.kPool+40;   // = CSignalGenerator::BarsNeeded()
  double equity=10000.0, peak=equity, maxDD=0.0;
  std::vector<Trade> trades;
  std::map<int,long> reasons; long rawSetups=0;
  long dayKey=-1; double dayStartEq=equity, dayRealized=0; int dayTrades=0, consec=0; bool dayHalt=false;
  long lastSetup=0; size_t i15=0,iH1=0, m1i=0;
  long skippedSizer=0, skippedEq=0, skippedStop=0, skippedDay=0, skippedSpread=0;

  for(int j=W; j+1<(int)m5.size(); j++){
    const long decision=m5[j].time+300;
    const long dk=ICT_FloorDiv(decision,86400);
    if(dk!=dayKey){ dayKey=dk; dayStartEq=equity; dayRealized=0; dayTrades=0; consec=0; dayHalt=false; }
    while(i15<m15.size() && m15[i15].time+900<=decision) i15++;
    while(iH1<h1.size() && h1[iH1].time+3600<=decision) iH1++;
    if(i15<30 || iH1<30) continue;
    const int n15=(int)std::min<size_t>(300,i15), nH1=(int)std::min<size_t>(300,iH1);
    SSMCSetup o;
    int dir=SMC_Evaluate(&m5[j-W+1],W,&m15[i15-n15],n15,&h1[iH1-nH1],nH1,p,o);
    if(o.rawDir!=0){ rawSetups++; reasons[o.reason]++; }
    if(dir==0) continue;
    if(o.setupId==lastSetup) continue;
    if(dayHalt || dayTrades>=maxTradesDay || consec>=maxConsecLoss){ skippedDay++; continue; }

    // ---- execution at next M5 open (EA PlaceTrade) ----
    const MqlRates &nx=m5[j+1];
    if(spread>maxSpreadPts*0.01){ skippedSpread++; continue; }
    const bool isBuy=(dir>0);
    const double bid=nx.open, ask=bid+spread, entryQuote=isBuy?ask:bid;
    if(isBuy ? !(entryQuote<=o.equilibrium) : !(entryQuote>=o.equilibrium)){ skippedEq++; continue; }
    const double slDist=isBuy? entryQuote-o.stopLoss : o.stopLoss-entryQuote;
    if(!(slDist>0) || (o.atr>0 && slDist>p.maxStopATR*o.atr)){ skippedStop++; continue; }
    SSizerRequest q; q.isBuy=isBuy; q.entryPrice=entryQuote; q.slPrice=o.stopLoss;
    q.tpPrice=isBuy? entryQuote+p.rr*slDist : entryQuote-p.rr*slDist;
    q.equity=equity; q.riskPercent=riskPct; q.maxRiskPercent=1.0; q.commissionPerLotPerSide=comm;
    q.slippagePrice=slip; q.spreadPrice=spread;
    q.dailyBudget=std::max(0.0,dayStartEq*dailyCapPct/100.0-std::max(0.0,-dayRealized)); q.existingVolume=0;
    SSizerResult rs; if(!SizerCalculate(spec,q,rs)){ skippedSizer++; continue; }
    lastSetup=o.setupId; dayTrades++;

    Trade t; t.setupId=o.setupId; t.dir=dir; t.session=o.session; t.entryTime=nx.time; t.sl=rs.slPrice; t.tp=rs.tpPrice; t.lots=rs.lots;
    t.entry=isBuy? entryQuote+slip : entryQuote-slip; t.riskMoney=rs.worstCaseLoss;
    // ---- walk M1 bars ----
    while(m1i<m1.size() && m1[m1i].time<nx.time) m1i++;
    size_t k=m1i; bool done=false; double exitPx=0; long exitT=0; std::string why;
    const double capMoney=dayStartEq*dailyCapPct/100.0;
    for(; k<m1.size() && !done; k++){
      const MqlRates &b=m1[k];
      // long closes at bid; short closes at ask = bid+spread
      double oB=b.open, hB=b.high, lB=b.low, cB=b.close;
      if(isBuy){
        if(oB<=t.sl){ exitPx=oB-slip; why="SL_GAP"; done=true; }
        else if(lB<=t.sl){ exitPx=t.sl-slip; why="SL"; done=true; }
        else if(hB>=t.tp){ exitPx=t.tp; why="TP"; done=true; }
      } else {
        if(oB+spread>=t.sl){ exitPx=oB+spread+slip; why="SL_GAP"; done=true; }
        else if(hB+spread>=t.sl){ exitPx=t.sl+slip; why="SL"; done=true; }
        else if(lB+spread<=t.tp){ exitPx=t.tp; why="TP"; done=true; }
      }
      if(!done){
        // daily cap on floating loss (SafetyGuard closes EA positions when breached); checked at M1 close,
        // only while still in the entry server day
        if(ICT_FloorDiv(b.time+60,86400)==dayKey){
          double px=isBuy? cB : cB+spread;
          double fl=(isBuy? px-t.entry : t.entry-px)*100.0*t.lots - 2*comm*t.lots;
          if(dayRealized+fl <= -capMoney){ exitPx=isBuy? px-slip : px+slip; why="DAILY_CAP"; done=true; }
        }
      }
      if(done) exitT=b.time;
    }
    if(!done) break;                     // data ended with an open trade: discard it
    t.exit=exitPx; t.exitTime=exitT; t.exitWhy=why;
    t.pnl=(isBuy? exitPx-t.entry : t.entry-exitPx)*100.0*t.lots - 2*comm*t.lots;
    t.r=t.pnl/(equity*riskPct/100.0);
    equity+=t.pnl; t.equityAfter=equity;
    // realized P&L belongs to the server day of the exit (EA counts deals by day)
    if(ICT_FloorDiv(exitT,86400)==dayKey){ dayRealized+=t.pnl; if(dayRealized<=-capMoney) dayHalt=true; }
    consec = t.pnl>0 ? 0 : consec+1;
    peak=std::max(peak,equity); maxDD=std::max(maxDD,(peak-equity)/peak);
    trades.push_back(t);
    // no new entries until the position is closed: jump the M5 cursor past the exit
    while(j+1<(int)m5.size() && m5[j+1].time+300<=exitT) j++;
  }

  // ---- outputs ----
  std::string csv=outPrefix+"_trades.csv";
  FILE *f=std::fopen(csv.c_str(),"w");
  std::fprintf(f,"entry_ny,exit_ny,dir,session,entry,sl,tp,lots,exit,exit_reason,risk_usd,pnl_usd,r_multiple,equity\n");
  for(auto &t:trades) std::fprintf(f,"%s,%s,%s,%s,%.2f,%.2f,%.2f,%.2f,%.2f,%s,%.2f,%.2f,%.3f,%.2f\n",NYStr(t.entryTime).c_str(),NYStr(t.exitTime).c_str(),
     t.dir>0?"BUY":"SELL",SessName(t.session),t.entry,t.sl,t.tp,t.lots,t.exit,t.exitWhy.c_str(),t.riskMoney,t.pnl,t.r,t.equityAfter);
  std::fclose(f);

  auto stats=[&](const char *name,auto pred){
    int n=0,w=0; double sr=0,gp=0,gl=0, eq=0, pk=0, dd=0; int streak=0,maxStreak=0;
    for(auto &t:trades){ if(!pred(t)) continue; n++; sr+=t.r; if(t.pnl>0){w++; gp+=t.pnl; streak=0;} else { gl-=t.pnl; streak++; maxStreak=std::max(maxStreak,streak);} eq+=t.r; pk=std::max(pk,eq); dd=std::max(dd,pk-eq); }
    char pf[16]; if(gl>0) std::snprintf(pf,sizeof pf,"%.2f",gp/gl); else std::snprintf(pf,sizeof pf,"-");
    std::printf("| %-14s | %5d | %5.1f%% | %+6.3f | %5s | %+7.1f | %5.1f | %3d |\n",name,n,n?100.0*w/n:0.0,n?sr/n:0.0,pf,sr,dd,maxStreak);
  };
  std::printf("\n### %s (variant: %s)\n\n",label.c_str(),variant.c_str());
  std::printf("Start $10,000 | end $%.2f (%+.2f%%) | max drawdown %.2f%% | costs: spread $%.2f, slippage $%.2f/fill, commission $%.2f/lot/side\n\n",
    equity,(equity/10000.0-1)*100,maxDD*100,spread,slip,comm);
  std::printf("| Slice          | Trades | Win %% | Avg R  | PF    | Sum R   | MaxDD R | Max L streak |\n|---|---:|---:|---:|---:|---:|---:|---:|\n");
  stats("ALL",[](const Trade&){return true;});
  stats("BUY",[](const Trade&t){return t.dir>0;});
  stats("SELL",[](const Trade&t){return t.dir<0;});
  stats("LONDON",[](const Trade&t){return t.session==SESSION_LONDON;});
  stats("NY_OPEN",[](const Trade&t){return t.session==SESSION_NY_OPEN;});
  stats("NY_CLOSE",[](const Trade&t){return t.session==SESSION_NY_CLOSE;});
  std::map<std::string,int> yrs; for(auto&t:trades) yrs[NYStr(t.entryTime).substr(0,4)]=1;
  for(auto &y:yrs){ std::string yy=y.first; stats(yy.c_str(),[yy](const Trade&t){return NYStr(t.entryTime).substr(0,4)==yy;}); }
  { double sd=0, cr=0; for(auto&t:trades){ double st=std::fabs(t.entry-t.sl); sd+=st; cr+=(spread+2*slip+2*comm/100.0)/st; }
    if(!trades.empty()) std::printf("\nAvg stop distance $%.2f | avg round-trip cost (spread+slippage+commission) = %.2fR per trade\n",sd/trades.size(),cr/trades.size()); }
  std::map<std::string,int> ex; for(auto&t:trades) ex[t.exitWhy]++;
  std::printf("\nExits:"); for(auto&e:ex) std::printf(" %s=%d",e.first.c_str(),e.second); std::printf("\n");
  std::printf("Completed retest patterns: %ld | filtered: aligned-fail=%ld session=%ld premium=%ld stop-range=%ld | passed=%ld\n",
    rawSetups,reasons[SMC_NOT_ALIGNED],reasons[SMC_OUTSIDE_SESSION],reasons[SMC_PREMIUM],reasons[SMC_STOP_RANGE],reasons[SMC_OK]);
  std::printf("Execution skips: day-limits=%ld eq-recheck=%ld stop-recheck=%ld sizer=%ld spread=%ld\n",skippedDay,skippedEq,skippedStop,skippedSizer,skippedSpread);
  // monthly R
  std::map<std::string,double> mon; std::map<std::string,int> monN;
  for(auto&t:trades){ std::string m=NYStr(t.entryTime).substr(0,7); mon[m]+=t.r; monN[m]++; }
  std::string mf=outPrefix+"_monthly.csv"; FILE *g=std::fopen(mf.c_str(),"w"); std::fprintf(g,"month,trades,sum_r\n");
  int posM=0; for(auto&m:mon){ std::fprintf(g,"%s,%d,%.3f\n",m.first.c_str(),monN[m.first],m.second); if(m.second>0) posM++; }
  std::fclose(g);
  std::printf("Months with trades: %zu | positive months: %d\n",mon.size(),posM);
  return 0;
}
