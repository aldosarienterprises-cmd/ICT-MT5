// P3 research harness. Same decision engine (SMC_Evaluate) and sizer (SizerCalculate) as the EA,
// same execution/safety model as tests/cpp/backtest_smc.cpp (P2 baseline, kept unchanged), plus:
//   - many configurations per run (data loaded once)
//   - period filter on ENTRY year (warm-up always uses all earlier data)
//   - per-trade diagnostics: gross R, MFE/MAE (R), minutes in trade, entry slip vs OB edge
//   - cost multiplier stress, execution timeframe M5 or M15, optional cost-ratio filter
//   - bootstrap 95% CI of mean net R (fixed seed, reproducible)
//
// Usage: backtest_research <out_dir> <config_file> <csv>...
// config file: one configuration per line:  name key=value key=value ...   ('#' = comment)
//   keys: tf=5|15  from=YYYY to=YYYY  cost=<mult>  rr=<x>  m15=0|1  london=0|1  nyopen=0|1  nyclose=0|1
//         fvg=0|1  costcap=<max cost in R, 0=off>  trades=0|1 (write trades csv)  slbuf=<x ATR>
//         maxstop=<x ATR> minstop=<x ATR>  kpool=<n>  expiry=<bars>  mss=<bars>
//         pool=0|1 (fractal | session pools)  entry=0|1 (market after retest | limit at OB edge from MSS)
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <string>
#include <vector>
#include <map>
#include <sstream>
#include <fstream>
#include <algorithm>
#include <random>
#include "mql5_shim.h"
#include "../../Include/ICT_SignalGenerator.mqh"
#include "../../Include/ICT_PositionSizer.mqh"

typedef std::vector<MqlRates> Bars;

// HistData: "YYYYMMDD HHMMSS;o;h;l;c;v" in NY local time  -> server = NY+7h, spread unknown (-1)
// MT5 export (ICT_ExportBars.mq5): "YYYY.MM.DD HH:MM,o,h,l,c,tickvol,spreadPoints" in SERVER time
static bool Load(const char *path, Bars &m1){
  FILE *f=std::fopen(path,"r"); if(!f){ std::fprintf(stderr,"cannot open %s\n",path); return false; }
  char line[256]; size_t before=m1.size();
  while(std::fgets(line,sizeof line,f)){
    int Y,Mo,D,h,mi,se=0,sp=-1; double o,hi,lo,c; long v; MqlRates r;
    if(std::sscanf(line,"%4d%2d%2d %2d%2d%2d;%lf;%lf;%lf;%lf;%ld",&Y,&Mo,&D,&h,&mi,&se,&o,&hi,&lo,&c,&v)==11)
      r.time=ICT_DaysFromCivil(Y,Mo,D)*86400L+h*3600L+mi*60L+se+7*3600;
    else if(std::sscanf(line,"%4d.%2d.%2d %2d:%2d,%lf,%lf,%lf,%lf,%ld,%d",&Y,&Mo,&D,&h,&mi,&o,&hi,&lo,&c,&v,&sp)==11)
      r.time=ICT_DaysFromCivil(Y,Mo,D)*86400L+h*3600L+mi*60L;
    else continue;
    r.open=o; r.high=hi; r.low=lo; r.close=c; r.tick_volume=1; r.spread=sp; r.real_volume=0;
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
    else { MqlRates &r=out.back(); r.high=std::max(r.high,b.high); r.low=std::min(r.low,b.low); r.close=b.close; r.spread=std::max(r.spread,b.spread); }
  }
  return out;
}

static int NYYear(long server){ return ICT_YearFromTime(server-7*3600); }
static std::string NYStr(long server){ long ny=server-7*3600; long d=ICT_FloorDiv(ny,86400); long s=ny-d*86400;
  long z=d+719468, era=(z>=0?z:z-146096)/146097, doe=z-era*146097, yoe=(doe-doe/1460+doe/36524-doe/146096)/365, y=yoe+era*400, doy=doe-(365*yoe+yoe/4-yoe/100), mp=(5*doy+2)/153, dd=doy-(153*mp+2)/5+1, mm=mp<10?mp+3:mp-9; if(mm<=2) y++;
  char b[32]; std::snprintf(b,sizeof b,"%04ld-%02ld-%02ld %02ld:%02ld",y,mm,dd,s/3600,(s/60)%60); return b; }
static const char* SessName(int s){ return s==SESSION_LONDON?"LONDON":s==SESSION_NY_OPEN?"NY_OPEN":s==SESSION_NY_CLOSE?"NY_CLOSE":"NONE"; }

struct Cfg {
  std::string name; int tf=5, from=0, to=9999, m15=1, london=0, nyopen=1, nyclose=1, fvg=1, trades=0, kpool=5, expiry=24, mss=12, pool=0, entry=0, h1=1, session=1;
  double cost=1.0, rr=3.0, costcap=0.0, slbuf=0.10, maxstop=4.0, minstop=0.5;
};

struct Trade {
  long entryTime=0, exitTime=0; int dir=0, session=0; double entry=0, sl=0, tp=0, lots=0, exit=0, pnl=0, r=0, grossR=0,
  mfeR=0, maeR=0, stopUsd=0, costR=0, obSlipR=0; std::string why;
};

struct Result { Cfg c; std::vector<Trade> t; long raw=0; std::map<int,long> reasons; double endEq=0, maxDD=0; long costCapped=0; };

static Result Run(const Cfg &c,const Bars &m1,const Bars &ex,const Bars &a1,const Bars &a2,long exSec,long a1Sec,long a2Sec){
  Result R; R.c=c;
  SSMCParams p; SMC_DefaultParams(p);
  p.m5Seconds=exSec; p.m15Seconds=a1Sec; p.h1Seconds=a2Sec;
  p.requireM15=(c.m15!=0); p.requireFVG=(c.fvg!=0); p.rr=c.rr; p.slBufferATR=c.slbuf; p.maxStopATR=c.maxstop; p.minStopATR=c.minstop;
  p.kPool=c.kpool; p.entryExpiry=c.expiry; p.mssWindow=c.mss; p.poolMode=c.pool; p.entryMode=c.entry; p.requireH1=(c.h1!=0); p.requireSession=(c.session!=0);
  if(c.pool==1) p.poolLookback=600;                                // covers previous trading day + today
  p.sessionMask=(c.london?KZ_MASK_LONDON:0)|(c.nyopen?KZ_MASK_NY_OPEN:0)|(c.nyclose?KZ_MASK_NY_CLOSE:0);
  const double baseSpread=0.25*c.cost, slip=0.30*c.cost, comm=3.50*c.cost;
  const double riskPct=1.0, dailyCapPct=2.0; const int maxTradesDay=3, maxConsecLoss=5;
  SSizerSpec spec; spec.tickSize=0.01; spec.tickValueLoss=1.0; spec.contractSize=100; spec.point=0.01;
  spec.volMin=0.01; spec.volMax=100; spec.volStep=0.01; spec.volLimit=0; spec.stopsLevelPoints=0; spec.sameCurrency=true;
  const int W=p.poolLookback+p.mssWindow+p.entryExpiry+p.kPool+40;
  double equity=10000.0, peak=equity, maxDD=0.0;
  long dayKey=-1; double dayStartEq=equity, dayRealized=0; int dayTrades=0, consec=0; bool dayHalt=false;
  long lastSetup=0; size_t i1=0,i2=0,m1i=0;
  for(int j=W; j+1<(int)ex.size(); j++){
    const long decision=ex[j].time+exSec;
    const int yr=NYYear(decision);
    if(yr>c.to) break;
    const long dk=ICT_FloorDiv(decision,86400);
    if(dk!=dayKey){ dayKey=dk; dayStartEq=equity; dayRealized=0; dayTrades=0; consec=0; dayHalt=false; }
    while(i1<a1.size() && a1[i1].time+a1Sec<=decision) i1++;
    while(i2<a2.size() && a2[i2].time+a2Sec<=decision) i2++;
    if(i1<30 || i2<30 || yr<c.from) continue;
    const int n1=(int)std::min<size_t>(300,i1), n2=(int)std::min<size_t>(300,i2);
    SSMCSetup o;
    const int dir=SMC_Evaluate(&ex[j-W+1],W,&a1[i1-n1],n1,&a2[i2-n2],n2,p,o);
    if(o.rawDir!=0){ R.raw++; R.reasons[o.reason]++; }
    if(dir==0 || o.setupId==lastSetup) continue;
    if(dayHalt || dayTrades>=maxTradesDay || consec>=maxConsecLoss) continue;
    const MqlRates &nx=ex[j+1];
    // spread: real broker spread if the data carries it (MT5 export), else the fixed assumption
    const double spread=(nx.spread>=0 ? nx.spread*0.01*std::max(1.0,c.cost) : baseSpread);
    if(spread>0.50) continue;                                       // InpMaxSpreadPoints=50
    const bool isBuy=(dir>0);
    const bool limit=(c.entry==1);
    // limit: entry quote = OB near edge (ask for buy limit / bid for sell limit), filled later or cancelled
    const double bid=nx.open, entryQuote=limit? o.entryRef : (isBuy? bid+spread : bid);
    if(isBuy ? !(entryQuote<=o.equilibrium) : !(entryQuote>=o.equilibrium)) continue;
    const double slDist=isBuy? entryQuote-o.stopLoss : o.stopLoss-entryQuote;
    if(!(slDist>0) || (o.atr>0 && slDist>p.maxStopATR*o.atr)) continue;
    const double rtCost=spread+2*slip+2*comm/100.0;                 // $/oz round trip
    if(c.costcap>0 && rtCost/slDist>c.costcap){ R.costCapped++; continue; }
    SSizerRequest q; q.isBuy=isBuy; q.entryPrice=entryQuote; q.slPrice=o.stopLoss;
    q.tpPrice=isBuy? entryQuote+p.rr*slDist : entryQuote-p.rr*slDist;
    q.equity=equity; q.riskPercent=riskPct; q.maxRiskPercent=1.0; q.commissionPerLotPerSide=comm;
    q.slippagePrice=slip; q.spreadPrice=spread;
    q.dailyBudget=std::max(0.0,dayStartEq*dailyCapPct/100.0-std::max(0.0,-dayRealized)); q.existingVolume=0;
    SSizerResult rs; if(!SizerCalculate(spec,q,rs)) continue;
    lastSetup=o.setupId;
    long fillTime=nx.time;
    if(limit){
      // wait for the fill on M1 bars; cancel on an exec-bar close beyond the OB far edge or on expiry
      const double far=isBuy? o.obLow : o.obHigh;
      const long expiryT=nx.time+(long)c.expiry*exSec;
      while(m1i<m1.size() && m1[m1i].time<nx.time) m1i++;
      bool filled=false, cancelled=false; size_t k=m1i; int jj=j+1;
      for(; k<m1.size(); k++){
        const MqlRates &b=m1[k];
        if(b.time>=expiryT){ cancelled=true; break; }
        while(jj<(int)ex.size() && ex[jj].time+exSec<=b.time){ if(isBuy? ex[jj].close<far : ex[jj].close>far){ cancelled=true; } jj++; }
        if(cancelled) break;
        const double sp=(b.spread>=0? b.spread*0.01*std::max(1.0,c.cost) : spread);
        if(isBuy ? (b.low+sp<=entryQuote) : (b.high>=entryQuote)){ filled=true; fillTime=b.time; break; }
      }
      if(!filled){ (void)cancelled; while(j+1<(int)ex.size() && ex[j+1].time+exSec<=(k<m1.size()?m1[k].time:ex.back().time)) j++; continue; }
    }
    dayTrades++;
    Trade t; t.dir=dir; t.session=o.session; t.entryTime=fillTime; t.sl=rs.slPrice; t.tp=rs.tpPrice; t.lots=rs.lots;
    t.entry=limit? entryQuote : (isBuy? entryQuote+slip : entryQuote-slip);   // limit fills have no slippage
    t.stopUsd=slDist; t.costR=rtCost/slDist;
    const double obEdge=isBuy? o.obHigh : o.obLow;
    t.obSlipR=(isBuy? entryQuote-obEdge : obEdge-entryQuote)/slDist;
    while(m1i<m1.size() && m1[m1i].time<fillTime) m1i++;
    bool done=false; double exitPx=0; long exitT=0; std::string why; double mfe=0, mae=0;
    const double capMoney=dayStartEq*dailyCapPct/100.0;
    const double refPx=entryQuote;                                  // gross reference (quote, no slippage)
    for(size_t k=m1i; k<m1.size() && !done; k++){
      const MqlRates &b=m1[k];
      const double sp=(b.spread>=0? b.spread*0.01*std::max(1.0,c.cost) : spread);
      const double oB=b.open,hB=b.high,lB=b.low,cB=b.close;
      if(isBuy){
        if(oB<=t.sl){ exitPx=oB-slip; why="SL_GAP"; done=true; }
        else if(lB<=t.sl){ exitPx=t.sl-slip; why="SL"; done=true; }
        else if(hB>=t.tp){ exitPx=t.tp; why="TP"; done=true; }
        mfe=std::max(mfe,(hB-refPx)/slDist); mae=std::max(mae,(refPx-lB)/slDist);
      } else {
        if(oB+sp>=t.sl){ exitPx=oB+sp+slip; why="SL_GAP"; done=true; }
        else if(hB+sp>=t.sl){ exitPx=t.sl+slip; why="SL"; done=true; }
        else if(lB+sp<=t.tp){ exitPx=t.tp; why="TP"; done=true; }
        mfe=std::max(mfe,(refPx-(lB+sp))/slDist); mae=std::max(mae,((hB+sp)-refPx)/slDist);
      }
      if(!done && ICT_FloorDiv(b.time+60,86400)==dayKey){
        const double px=isBuy? cB : cB+sp;
        const double fl=(isBuy? px-t.entry : t.entry-px)*100.0*t.lots-2*comm*t.lots;
        if(dayRealized+fl<=-capMoney){ exitPx=isBuy? px-slip : px+slip; why="DAILY_CAP"; done=true; }
      }
      if(done) exitT=b.time;
    }
    if(!done) break;
    t.exit=exitPx; t.exitTime=exitT; t.why=why; t.mfeR=std::min(mfe,c.rr); t.maeR=std::min(mae,1.0);
    t.pnl=(isBuy? exitPx-t.entry : t.entry-exitPx)*100.0*t.lots-2*comm*t.lots;
    t.r=t.pnl/(equity*riskPct/100.0);
    t.grossR=(isBuy? exitPx-refPx : refPx-exitPx)/slDist + (why!="TP"? 0.0 : 0.0);
    if(why=="SL"||why=="SL_GAP") t.grossR=(isBuy? (exitPx+slip)-refPx : refPx-(exitPx-slip))/slDist;
    equity+=t.pnl;
    if(ICT_FloorDiv(exitT,86400)==dayKey){ dayRealized+=t.pnl; if(dayRealized<=-capMoney) dayHalt=true; }
    consec=t.pnl>0?0:consec+1;
    peak=std::max(peak,equity); maxDD=std::max(maxDD,(peak-equity)/peak);
    R.t.push_back(t);
    while(j+1<(int)ex.size() && ex[j+1].time+exSec<=exitT) j++;
  }
  R.endEq=equity; R.maxDD=maxDD;
  return R;
}

struct Stats { int n=0; double win=0, avgR=0, pf=0, sumR=0, ddR=0, lo=0, hi=0, perYear=0, avgCostR=0, avgStop=0, grossAvgR=0; int posYears=0, years=0; };

static Stats Summ(const Result &R){
  Stats s; const auto &T=R.t; s.n=(int)T.size(); if(!s.n) return s;
  double gp=0,gl=0,eq=0,pk=0; int w=0; std::map<int,double> yr;
  for(auto &t:T){ s.sumR+=t.r; if(t.pnl>0){w++;gp+=t.pnl;} else gl-=t.pnl; eq+=t.r; pk=std::max(pk,eq); s.ddR=std::max(s.ddR,pk-eq);
    s.avgCostR+=t.costR; s.avgStop+=t.stopUsd; s.grossAvgR+=t.grossR; yr[NYYear(t.entryTime)]+=t.r; }
  s.win=100.0*w/s.n; s.avgR=s.sumR/s.n; s.pf=gl>0?gp/gl:99; s.avgCostR/=s.n; s.avgStop/=s.n; s.grossAvgR/=s.n;
  const int y0=std::max(R.c.from,2018), y1=std::min(R.c.to,2025); s.years=y1-y0+1; s.perYear=(double)s.n/s.years;
  for(int y=y0;y<=y1;y++) if(yr.count(y) && yr[y]>0) s.posYears++;
  std::mt19937_64 g(12345); std::uniform_int_distribution<int> u(0,s.n-1); std::vector<double> means;
  for(int b=0;b<10000;b++){ double m=0; for(int i=0;i<s.n;i++) m+=T[u(g)].r; means.push_back(m/s.n); }
  std::sort(means.begin(),means.end()); s.lo=means[250]; s.hi=means[9749];
  return s;
}

int main(int argc,char **argv){
  if(argc<4){ std::fprintf(stderr,"usage: %s out_dir config_file csv...\n",argv[0]); return 2; }
  const std::string outDir=argv[1];
  Bars m1; for(int i=3;i<argc;i++) if(!Load(argv[i],m1)) return 2;
  std::sort(m1.begin(),m1.end(),[](const MqlRates&a,const MqlRates&b){return a.time<b.time;});
  m1.erase(std::unique(m1.begin(),m1.end(),[](const MqlRates&a,const MqlRates&b){return a.time==b.time;}),m1.end());
  const Bars m5=Aggregate(m1,300), m15=Aggregate(m1,900), h1=Aggregate(m1,3600), h4=Aggregate(m1,14400);
  std::vector<Cfg> cfgs; std::ifstream in(argv[2]); std::string line;
  while(std::getline(in,line)){
    if(line.empty()||line[0]=='#') continue; std::istringstream ss(line); Cfg c; ss>>c.name; std::string kv;
    while(ss>>kv){ auto e=kv.find('='); if(e==std::string::npos) continue; std::string k=kv.substr(0,e); double v=std::atof(kv.c_str()+e+1);
      if(k=="tf")c.tf=(int)v; else if(k=="from")c.from=(int)v; else if(k=="to")c.to=(int)v; else if(k=="cost")c.cost=v; else if(k=="rr")c.rr=v;
      else if(k=="m15")c.m15=(int)v; else if(k=="london")c.london=(int)v; else if(k=="nyopen")c.nyopen=(int)v; else if(k=="nyclose")c.nyclose=(int)v;
      else if(k=="fvg")c.fvg=(int)v; else if(k=="costcap")c.costcap=v; else if(k=="trades")c.trades=(int)v; else if(k=="slbuf")c.slbuf=v;
      else if(k=="maxstop")c.maxstop=v; else if(k=="minstop")c.minstop=v; else if(k=="kpool")c.kpool=(int)v; else if(k=="expiry")c.expiry=(int)v; else if(k=="mss")c.mss=(int)v; else if(k=="pool")c.pool=(int)v; else if(k=="entry")c.entry=(int)v; else if(k=="h1")c.h1=(int)v; else if(k=="session")c.session=(int)v;
      else { std::fprintf(stderr,"unknown key %s\n",k.c_str()); return 2; } }
    cfgs.push_back(c);
  }
  std::printf("| Config | Period | Trades | /yr | Win%% | Avg net R | 95%% CI net R | PF | Sum R | MaxDD R | MaxDD %% | +Years | Avg stop $ | Cost R | Gross R |\n");
  std::printf("|---|---|---:|---:|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|\n");
  for(const Cfg &c:cfgs){
    const Result R = (c.tf==15) ? Run(c,m1,m15,h1,h4,900,3600,14400) : Run(c,m1,m5,m15,h1,300,900,3600);
    const Stats s=Summ(R);
    char per[32]; std::snprintf(per,sizeof per,"%d-%d",std::max(c.from,2018),std::min(c.to,2025));
    std::printf("| %s | %s | %d | %.1f | %.1f | %+.3f | [%+.3f, %+.3f] | %.2f | %+.1f | %.1f | %.1f | %d/%d | %.2f | %.2f | %+.3f |\n",
      c.name.c_str(),per,s.n,s.perYear,s.win,s.avgR,s.lo,s.hi,s.pf,s.sumR,s.ddR,R.maxDD*100,s.posYears,s.years,s.avgStop,s.avgCostR,s.grossAvgR);
    std::fprintf(stderr,"FUNNEL %s: raw=%ld notAligned=%ld session=%ld premium=%ld stopRange=%ld passed=%ld trades=%d\n",c.name.c_str(),R.raw,
      R.reasons.count(SMC_NOT_ALIGNED)?R.reasons.at(SMC_NOT_ALIGNED):0,R.reasons.count(SMC_OUTSIDE_SESSION)?R.reasons.at(SMC_OUTSIDE_SESSION):0,
      R.reasons.count(SMC_PREMIUM)?R.reasons.at(SMC_PREMIUM):0,R.reasons.count(SMC_STOP_RANGE)?R.reasons.at(SMC_STOP_RANGE):0,
      R.reasons.count(SMC_OK)?R.reasons.at(SMC_OK):0,(int)R.t.size());
    std::fflush(stdout);
    if(c.trades){
      FILE *f=std::fopen((outDir+"/"+c.name+"_trades.csv").c_str(),"w");
      std::fprintf(f,"entry_ny,exit_ny,dir,session,entry,sl,tp,lots,exit,exit_reason,stop_usd,cost_r,ob_slip_r,mfe_r,mae_r,gross_r,net_r,minutes\n");
      for(auto &t:R.t) std::fprintf(f,"%s,%s,%s,%s,%.2f,%.2f,%.2f,%.2f,%.2f,%s,%.2f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%ld\n",NYStr(t.entryTime).c_str(),NYStr(t.exitTime).c_str(),
        t.dir>0?"BUY":"SELL",SessName(t.session),t.entry,t.sl,t.tp,t.lots,t.exit,t.why.c_str(),t.stopUsd,t.costR,t.obSlipR,t.mfeR,t.maeR,t.grossR,t.r,(t.exitTime-t.entryTime)/60);
      std::fclose(f);
    }
  }
  return 0;
}
