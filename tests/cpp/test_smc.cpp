// P2 unit tests for the pure SMC rule functions in Include/*.mqh (the exact files the EA compiles).
// Build & run: tests/run_tests.sh
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "mql5_shim.h"
#include "../../Include/ICT_KillZones.mqh"
#include "../../Include/ICT_OrderBlocks.mqh"
#include "../../Include/ICT_LiquidityPools.mqh"
#include "../../Include/ICT_MarketStructure.mqh"
#include "../../Include/ICT_SignalGenerator.mqh"

static int g_pass=0, g_fail=0;
#define CHECK(cond,msg) do{ if(cond){g_pass++;} else {g_fail++; std::printf("  FAIL: %s (line %d)\n",msg,__LINE__);} }while(0)

// ---- bar builders ----
typedef std::vector<MqlRates> Bars;
static MqlRates B(double o,double h,double l,double c){ MqlRates r; r.time=0; r.open=o; r.high=h; r.low=l; r.close=c; r.tick_volume=1; r.spread=0; r.real_volume=0; return r; }
static Bars Mirror(const Bars &in){ Bars out=in; for(auto &r:out){ double h=r.high,l=r.low; r.open=-r.open; r.close=-r.close; r.high=-l; r.low=-h; } return out; }

static long UTC(int y,int mo,int d,int h,int mi){ return ICT_DaysFromCivil(y,mo,d)*86400L+h*3600L+mi*60L; }
static int  HourOf(long t){ return ICT_MinuteOfDay(t)/60; }

static void TestCalendar(){
  std::printf("[calendar]\n");
  CHECK(ICT_DaysFromCivil(1970,1,1)==0,"epoch");
  CHECK(ICT_DaysFromCivil(2024,1,1)==19723,"2024-01-01 days");
  CHECK(ICT_WeekdayFromDays(ICT_DaysFromCivil(2026,11,30))==1,"2026-11-30 is Monday");
  CHECK(ICT_YearFromTime(UTC(2024,12,31,23,59))==2024 && ICT_YearFromTime(UTC(2025,1,1,0,0))==2025,"year boundary");
  // exhaustive round-trip of the year function for every day 1990..2060
  bool ok=true; for(int y=1990;y<=2060;y++){ if(ICT_YearFromTime(ICT_DaysFromCivil(y,1,1)*86400L)!=y || ICT_YearFromTime(ICT_DaysFromCivil(y,12,31)*86400L+86399)!=y) ok=false; }
  CHECK(ok,"year round-trip 1990..2060");
}

static void TestDST(){
  std::printf("[US DST]\n");
  // Known transitions (2nd Sun Mar 07:00 UTC, 1st Sun Nov 06:00 UTC)
  struct { int y,ms,ns; } tr[]={{2024,10,3},{2025,9,2},{2026,8,1},{2027,14,7}};
  for(auto &t:tr){
    CHECK(ICT_NthSunday(t.y,3,2)==ICT_DaysFromCivil(t.y,3,t.ms),"2nd Sunday March");
    CHECK(ICT_NthSunday(t.y,11,1)==ICT_DaysFromCivil(t.y,11,t.ns),"1st Sunday November");
    CHECK(!ICT_IsUSDST(UTC(t.y,3,t.ms,6,59)) &&  ICT_IsUSDST(UTC(t.y,3,t.ms,7,0)),"DST starts 07:00 UTC");
    CHECK( ICT_IsUSDST(UTC(t.y,11,t.ns,5,59)) && !ICT_IsUSDST(UTC(t.y,11,t.ns,6,0)),"DST ends 06:00 UTC");
  }
  CHECK(ICT_NYOffsetSeconds(UTC(2025,7,1,12,0))==-4*3600,"July = EDT");
  CHECK(ICT_NYOffsetSeconds(UTC(2025,1,15,12,0))==-5*3600,"January = EST");
}

static void TestServerModels(){
  std::printf("[server time models]\n");
  // IC Markets NY+7: 14:30 server = 07:30 NY, winter and summer.
  long sW=UTC(2025,1,15,14,30), sS=UTC(2025,7,15,14,30);  // used as server clock values
  CHECK(HourOf(ICT_ServerToNY(sW,SERVER_TZ_NY_PLUS7,0))==7,"NY+7 winter");
  CHECK(HourOf(ICT_ServerToNY(sS,SERVER_TZ_NY_PLUS7,0))==7,"NY+7 summer");
  // NY+7 -> UTC: winter server = UTC+2, summer server = UTC+3
  CHECK(ICT_ServerToUTC(sW,SERVER_TZ_NY_PLUS7,0)==sW-2*3600,"NY+7 winter = UTC+2");
  CHECK(ICT_ServerToUTC(sS,SERVER_TZ_NY_PLUS7,0)==sS-3*3600,"NY+7 summer = UTC+3");
  CHECK(ICT_ExpectedServerOffset(UTC(2025,1,15,12,0),SERVER_TZ_NY_PLUS7,0)==2*3600,"expected offset winter");
  CHECK(ICT_ExpectedServerOffset(UTC(2025,7,15,12,0),SERVER_TZ_NY_PLUS7,0)==3*3600,"expected offset summer");
  // Fixed UTC+0 server (e.g. Exness): 12:30 server = 12:30 UTC = 07:30 EST (winter) / 08:30 EDT (summer)
  CHECK(HourOf(ICT_ServerToNY(UTC(2025,1,15,12,30),SERVER_TZ_FIXED_UTC,0))==7,"UTC+0 winter");
  CHECK(HourOf(ICT_ServerToNY(UTC(2025,7,15,12,30),SERVER_TZ_FIXED_UTC,0))==8,"UTC+0 summer (DST)");
  // Round trip NY+7 for every hour of 2024-2026 except the Sunday 02:00 NY transition hours
  int bad=0; for(long u=UTC(2024,1,1,0,0); u<UTC(2027,1,1,0,0); u+=3600){
    long server=u+ICT_ExpectedServerOffset(u,SERVER_TZ_NY_PLUS7,0);
    if(ICT_ServerToUTC(server,SERVER_TZ_NY_PLUS7,0)!=u) bad++;
    if(ICT_ServerToNY(server,SERVER_TZ_NY_PLUS7,0)!=ICT_NYFromUTC(u)) bad++;
  }
  CHECK(bad<=6,"NY+7 round trip (<=1 ambiguous hour per transition)");
  std::printf("  NY+7 round-trip mismatches over 3 years: %d (transition hours only)\n",bad);
}

static void TestSessions(){
  std::printf("[sessions]\n");
  long ny=ICT_DaysFromCivil(2025,7,15)*86400L;
  CHECK(KZ_SessionAtNY(ny+2*3600+59*60)==SESSION_NONE,"02:59 none");
  CHECK(KZ_SessionAtNY(ny+3*3600)==SESSION_LONDON,"03:00 London");
  CHECK(KZ_SessionAtNY(ny+5*3600)==SESSION_NONE,"05:00 none (end exclusive)");
  CHECK(KZ_SessionAtNY(ny+7*3600)==SESSION_NY_OPEN,"07:00 NY open");
  CHECK(KZ_SessionAtNY(ny+9*3600+59*60)==SESSION_NY_OPEN,"09:59 NY open");
  CHECK(KZ_SessionAtNY(ny+10*3600)==SESSION_NONE,"10:00 none");
  CHECK(KZ_SessionAtNY(ny+15*3600)==SESSION_NY_CLOSE,"15:00 NY close");
  CHECK(KZ_SessionAtNY(ny+17*3600)==SESSION_NONE,"17:00 none");
  int def=KZ_MASK_NY_OPEN|KZ_MASK_NY_CLOSE;
  CHECK(!KZ_SessionAllowed(SESSION_LONDON,def) && KZ_SessionAllowed(SESSION_NY_OPEN,def) && KZ_SessionAllowed(SESSION_NY_CLOSE,def),"default gold mask");
  CHECK(KZ_SessionAllowed(SESSION_LONDON,def|KZ_MASK_LONDON),"London enabled by mask");
  // Regression of the v1.02 defect: in July the old code (UTC-5) put 07:00 EDT (11:00 UTC) at 06:00 -> outside NY open.
  long u=UTC(2025,7,15,11,0);
  CHECK(KZ_SessionAtNY(ICT_NYFromUTC(u))==SESSION_NY_OPEN,"11:00 UTC July = 07:00 NY open (DST-aware)");
  CHECK(KZ_SessionAtNY(u-5*3600)==SESSION_NONE,"old fixed UTC-5 logic would miss it");
}

static void TestOrderBlocks(){
  std::printf("[order blocks]\n");
  // idx: 0 up,1 up,2 DOWN (OB 100-102 range: h=102,l=99),3 displacement up (close 104>102),4 up,5 up away
  Bars b={B(98,99,97.5,99),B(99,100,98.5,100),B(101,102,99,99.5),B(99.5,104.5,99.4,104),B(104,106,103.8,105.5),B(105.5,108,105,107.5)};
  int n=(int)b.size();
  CHECK(OB_FindLastOpposingCandle(b.data(),0,2,+1)==2,"bull OB = last down candle before displacement");
  CHECK(OB_DisplacementBar(b.data(),2,n-1,3,+1)==3,"displacement close above OB high");
  // REGRESSION (v1.02 defect): price far ABOVE a bullish OB must NOT invalidate it.
  CHECK(!OB_IsInvalidated(b.data(),2,n-1,+1),"bull OB stays valid while price moves up/away");
  CHECK(OB_FirstTouch(b.data(),2,4,n-1,+1)==-1,"no retest yet");
  // retest: wick into zone down to 99.2 (below OB high 102, above low 99), closes 101 -> touch, still valid
  b.push_back(B(107,107.2,99.2,101)); n=(int)b.size();
  CHECK(OB_FirstTouch(b.data(),2,4,n-1,+1)==n-1,"retest bar detected");
  CHECK(!OB_IsInvalidated(b.data(),2,n-1,+1),"close inside zone keeps OB valid");
  // wick BELOW OB low without closing below: still valid
  b.push_back(B(101,101.5,98.0,100.2)); n=(int)b.size();
  CHECK(!OB_IsInvalidated(b.data(),2,n-1,+1),"wick below low, close above: valid");
  // close below OB low -> invalid
  b.push_back(B(100.2,100.4,98.3,98.9)); n=(int)b.size();
  CHECK(OB_IsInvalidated(b.data(),2,n-1,+1),"close below OB low invalidates bull OB");
  // Mirror: identical sequence reflected = bearish OB, same answers
  Bars m=Mirror(b); int k=(int)m.size();
  CHECK(OB_FindLastOpposingCandle(m.data(),0,2,-1)==2,"bear OB mirrored");
  CHECK(!OB_IsInvalidated(m.data(),2,5,-1),"bear OB stays valid while price moves down/away");
  CHECK(!OB_IsInvalidated(m.data(),2,k-2,-1),"bear: wick above high, close below: valid");
  CHECK(OB_IsInvalidated(m.data(),2,k-1,-1),"bear: close above OB high invalidates");
  // Mirrored accessors agree with explicit bearish reading
  CHECK(ICT_H(m.data(),2,-1)==b[2].high && ICT_L(m.data(),2,-1)==b[2].low,"mirror accessor identity");
}

// V-shaped swing low at index 3 (low 95), strength k=2, then flat bars above it.
static Bars SwingLowSeries(){
  return {B(100,100.5,99,99.5),B(99.5,99.8,97,97.5),B(97.5,97.8,96,96.2),B(96.2,96.5,95,96),
          B(96,97.5,95.8,97.2),B(97.2,98.6,97,98.4),B(98.4,99,97.8,98.6),B(98.6,99.2,98,98.8)};
}
static void TestLiquidity(){
  std::printf("[liquidity sweep]\n");
  Bars b=SwingLowSeries(); int n=(int)b.size(); double lvl=0;
  CHECK(LIQ_IsSwingLow(b.data(),3,2,n-1,+1),"swing low confirmed");
  CHECK(!LIQ_IsSwingLow(b.data(),3,2,4,+1),"not confirmed with only 1 bar on the right (no lookahead)");
  // sweep: wick to 94.6 (< 95) and close 96.4 (> 95)
  Bars s1=b; s1.push_back(B(98.8,99,94.6,96.4)); int e=(int)s1.size()-1;
  CHECK(LIQ_SweepAt(s1.data(),e,2,50,+1,lvl) && lvl==95.0,"wick through + close back = SWEEP of SSL 95");
  CHECK(!LIQ_PoolTakenAt(s1.data(),e,2,50,+1),"sweep is not a breakout");
  // breakout: close 94.8 (< 95) -> not a sweep, pool taken
  Bars s2=b; s2.push_back(B(98.8,99,94.5,94.8)); e=(int)s2.size()-1;
  CHECK(!LIQ_SweepAt(s2.data(),e,2,50,+1,lvl),"close beyond pool is NOT a sweep");
  CHECK(LIQ_PoolTakenAt(s2.data(),e,2,50,+1),"close beyond pool = taken");
  // already-taken pool cannot be swept later
  Bars s3=s2; s3.push_back(B(94.8,96,94.4,95.5)); e=(int)s3.size()-1;
  CHECK(!LIQ_SweepAt(s3.data(),e,2,50,+1,lvl),"pool broken earlier is not intact -> no sweep");
  // sweep of a pool that is outside lookback is ignored
  CHECK(!LIQ_SweepAt(s1.data(),(int)s1.size()-1,2,3,+1,lvl),"pool beyond lookback ignored");
  // touching exactly the level (no penetration) is not a sweep
  Bars s4=b; s4.push_back(B(98.8,99,95.0,96.4)); e=(int)s4.size()-1;
  CHECK(!LIQ_SweepAt(s4.data(),e,2,50,+1,lvl),"equal low touch without penetration is not a sweep");
  // Mirror -> buy-side sweep before a short, level reported as a real price (+95 mirrored = -95 -> 95 high)
  Bars m=Mirror(s1); e=(int)m.size()-1;
  CHECK(LIQ_SweepAt(m.data(),e,2,50,-1,lvl) && lvl==-95.0,"BSL sweep mirrored (level as real price)");
}

// Zig-zag with rising swings: legs up/down, each leg `len` bars. Returns closes path.
static Bars ZigZag(double start,const std::vector<double> &pivots,int len){
  Bars b; double p=start;
  for(double tgt:pivots){ double step=(tgt-p)/len; for(int i=0;i<len;i++){ double o=p, c=p+step; b.push_back(c>=o ? B(o,c+0.05,o-0.01,c) : B(o,o+0.01,c-0.05,c)); p=c; } }
  return b;
}
static void TestStructure(){
  std::printf("[market structure / MTF]\n");
  // Higher highs & higher lows: 100->110->105->115->108->120
  Bars up=ZigZag(100,{110,105,115,108,120},4); int n=(int)up.size();
  int bb,ev; double sh,sl;
  CHECK(MS_TrendEx(up.data(),n-1,2,bb,ev,sh,sl)==1,"uptrend = bullish");
  CHECK(ev==MS_EVENT_BOS,"continuation break labelled BOS");
  Bars dn=Mirror(up);
  CHECK(MS_Trend(dn.data(),n-1,2)==-1,"mirrored = bearish");
  // Reversal: uptrend then a close below the last confirmed swing low (108) -> CHoCH, bearish
  Bars rev=ZigZag(100,{110,105,115,108,120,104},4); int m=(int)rev.size();
  CHECK(MS_TrendEx(rev.data(),m-1,2,bb,ev,sh,sl)==-1 && ev==MS_EVENT_CHOCH,"break against trend = CHoCH");
  // Wick-only break must NOT flip structure: append bar with low far below swing low but close above
  Bars w=up; double lastSL=0; { int b2,e2; double h2; MS_TrendEx(w.data(),n-1,2,b2,e2,h2,lastSL); }
  w.push_back(B(119,119.5,lastSL-3.0,119.0));
  CHECK(MS_Trend(w.data(),(int)w.size()-1,2)==1,"wick below swing low (close above) does not break structure");
  // Trend persists on bars without a break (old code reset to NEUTRAL)
  Bars f=up; for(int i=0;i<6;i++) f.push_back(B(119.8,119.95,119.7,119.85));
  CHECK(MS_Trend(f.data(),(int)f.size()-1,2)==1,"trend persists through inside bars");
  // No-lookahead: a swing needs k bars on its right; trend at bar index t uses only bars <= t
  CHECK(MS_Trend(up.data(),3,2)==0,"not enough bars -> undefined");
  // Alignment
  CHECK(MS_Aligned(up.data(),n,2,up.data(),n,2,+1),"H1 & M15 bullish -> aligned long");
  CHECK(!MS_Aligned(up.data(),n,2,dn.data(),n,2,+1),"M15 bearish blocks long");
  CHECK(!MS_Aligned(dn.data(),n,2,up.data(),n,2,+1),"H1 bearish blocks long");
  CHECK(MS_Aligned(dn.data(),n,2,dn.data(),n,2,-1),"both bearish -> aligned short");
  // ClosedCount: H1 bars at 09:00 and 10:00; at 10:05 only the 09:00 bar is closed
  Bars h(2); h[0]=B(1,1,1,1); h[1]=B(1,1,1,1); h[0].time=9*3600; h[1].time=10*3600;
  CHECK(ICT_ClosedCount(h.data(),2,3600,10*3600+300)==1,"forming H1 bar excluded");
  CHECK(ICT_ClosedCount(h.data(),2,3600,11*3600)==2,"H1 bar included once closed");
}

// ---- end-to-end engine scenario ----
static void Leg(Bars &b,double to,int n){ double p=b.back().close, st=(to-p)/n; for(int i=0;i<n;i++){ double o=p,c=p+st; b.push_back(c>=o?B(o,c+0.03,o-0.01,c):B(o,o+0.01,c-0.03,c)); p=c; } }
struct Scenario { Bars m5; int sweep, ob, mss, retest; };
// opts: sweepLow (98.7 = sweep; 99.05 = no penetration), sweepClose (99.3 = reclaim; 98.9 = breakout),
//       retestClose, invalidateOB
static Scenario BuildLong(double sweepLow=98.7,double sweepClose=99.3,double retestClose=99.8,bool invalidateOB=false){
  Scenario sc; Bars &b=sc.m5;
  b.push_back(B(100.4,100.43,100.39,100.4));
  for(int i=0;i<22;i++){ Leg(b,100.8,3); Leg(b,100.2,3); }      // range 100.2-100.8 (~132 bars)
  Leg(b,99.0,6);                                                  // into pool low 99.0
  b.back().low=99.0-0.0;  double poolLow=b.back().low;
  Leg(b,101.0,6);                                                 // internal high 101.0 (ref)
  Leg(b,99.4,6);                                                  // descend toward pool (lows stay > 99)
  (void)poolLow;
  sc.sweep=(int)b.size(); b.push_back(B(99.4,99.45,sweepLow,sweepClose));     // SWEEP bar
  sc.ob=(int)b.size();    b.push_back(B(99.35,99.5,99.0,99.2));               // last down-close candle = OB [99.0,99.5]
  b.push_back(B(99.2,100.1,99.15,100.0));                                     // displacement
  b.push_back(B(100.0,101.0,99.9,100.9));                                     // FVG: low 99.9 > high(ob)=99.5
  sc.mss=(int)b.size();   b.push_back(B(100.9,101.6,100.8,101.5));            // MSS: close 101.5 > 101.0
  b.push_back(B(101.5,102.5,101.4,102.3));
  b.push_back(B(102.3,102.4,101.6,101.7));
  b.push_back(B(101.7,101.8,100.6,100.7));
  if(invalidateOB) b.push_back(B(100.7,100.8,98.8,98.9));                     // close below OB low
  sc.retest=(int)b.size(); b.push_back(B(100.7,100.75,99.45,retestClose));    // first retest of OB
  return sc;
}
static void Stamp(Bars &b,long periodSec,long lastOpen){ int n=(int)b.size(); for(int i=0;i<n;i++) b[i].time=lastOpen-(long)(n-1-i)*periodSec; }
static Bars Htf(bool bullish){ Bars u=ZigZag(100,{110,105,115,108,120,112,125},4); return bullish?u:Mirror(u); }
static SSMCParams TestParams(){ SSMCParams p; SMC_DefaultParams(p); p.poolLookback=60; p.mssWindow=12; p.entryExpiry=24; return p; }
static int Eval(Bars m5,Bars m15,Bars h1,long retestOpenServer,SSMCSetup &o,const SSMCParams &p){
  Stamp(m5,300,retestOpenServer); long decision=retestOpenServer+300;
  Stamp(m15,900,decision-900); Stamp(h1,3600,decision-3600);
  return SMC_Evaluate(m5.data(),(int)m5.size(),m15.data(),(int)m15.size(),h1.data(),(int)h1.size(),p,o);
}
static void TestEngine(){
  std::printf("[signal engine end-to-end]\n");
  SSMCParams p=TestParams(); SSMCSetup o;
  // retest bar opens 07:55 NY (NY+7 server 14:55) -> decision 08:00 NY, inside NY open
  long srv=UTC(2025,7,15,14,55);
  Scenario sc=BuildLong();
  int d=Eval(sc.m5,Htf(true),Htf(true),srv,o,p);
  CHECK(d==1 && o.reason==SMC_OK,"full long setup -> BUY");
  std::printf("  long: reason=%d sweep=%d ob=%d mss=%d entry=%d pool=%.2f sweepLow=%.2f ob=[%.2f,%.2f] eq=%.3f entry=%.2f sl=%.3f tp=%.3f atr=%.3f\n",
     o.reason,o.sweepBar,o.obBar,o.mssBar,o.entryBar,o.poolLevel,o.sweepExtreme,o.obLow,o.obHigh,o.equilibrium,o.entryRef,o.stopLoss,o.takeProfit,o.atr);
  CHECK(o.sweepBar==sc.sweep && o.obBar==sc.ob && o.mssBar==sc.mss && o.entryBar==sc.retest,"bars identified");
  double poolExp=1e9; for(int i=sc.sweep-20;i<sc.sweep;i++) poolExp=std::fmin(poolExp,sc.m5[i].low);
  CHECK(std::fabs(o.poolLevel-poolExp)<1e-9 && o.sweepExtreme==98.7,"pool = actual swing low, sweep extreme = wick");
  CHECK(o.stopLoss<o.sweepExtreme,"stop beyond the sweep");
  CHECK(std::fabs((o.takeProfit-o.entryRef)-3.0*(o.entryRef-o.stopLoss))<1e-9,"TP = 3R");
  // Mandatory sweep
  { Scenario x=BuildLong(99.05); CHECK(Eval(x.m5,Htf(true),Htf(true),srv,o,p)==0 && o.reason==SMC_NO_SETUP,"no sweep (no penetration) -> no trade"); }
  { Scenario x=BuildLong(98.7,98.9); CHECK(Eval(x.m5,Htf(true),Htf(true),srv,o,p)==0 && o.reason==SMC_NO_SETUP,"breakout close (no reclaim) -> no trade"); }
  // OB invalidation
  { Scenario x=BuildLong(98.7,99.3,99.8,true); CHECK(Eval(x.m5,Htf(true),Htf(true),srv,o,p)==0 && o.reason==SMC_NO_SETUP,"OB closed through before retest -> no trade"); }
  // Alignment
  CHECK(Eval(sc.m5,Htf(true),Htf(false),srv,o,p)==0 && o.reason==SMC_NOT_ALIGNED,"H1 bearish -> blocked");
  CHECK(Eval(sc.m5,Htf(false),Htf(true),srv,o,p)==0 && o.reason==SMC_NOT_ALIGNED,"M15 bearish -> blocked");
  { SSMCParams q=p; q.requireM15=false;
    CHECK(Eval(sc.m5,Htf(false),Htf(true),srv,o,q)==1,"requireM15=false: M15 bearish allowed when H1 bullish");
    CHECK(Eval(sc.m5,Htf(true),Htf(false),srv,o,q)==0 && o.reason==SMC_NOT_ALIGNED,"requireM15=false: H1 still mandatory"); }
  // Premium
  { Scenario x=BuildLong(98.7,99.3,100.65); CHECK(Eval(x.m5,Htf(true),Htf(true),srv,o,p)==0 && o.reason==SMC_PREMIUM,"retest close above equilibrium -> blocked"); }
  // Sessions (DST): NY+7 server 18:55 -> 12:00 NY decision -> outside
  CHECK(Eval(sc.m5,Htf(true),Htf(true),UTC(2025,7,15,18,55),o,p)==0 && o.reason==SMC_OUTSIDE_SESSION,"12:00 NY -> outside kill zone");
  // Fixed-UTC server (UTC+0): 10:55 open -> 11:00 UTC decision = 07:00 EDT (inside) in July, 06:00 EST (outside) in January
  { SSMCParams q=p; q.tzMode=SERVER_TZ_FIXED_UTC; q.fixedOffsetHours=0;
    CHECK(Eval(sc.m5,Htf(true),Htf(true),UTC(2025,7,15,10,55),o,q)==1,"UTC server, July 11:00 UTC = 07:00 EDT -> allowed");
    CHECK(Eval(sc.m5,Htf(true),Htf(true),UTC(2025,1,15,10,55),o,q)==0 && o.reason==SMC_OUTSIDE_SESSION,"UTC server, Jan 11:00 UTC = 06:00 EST -> outside"); }
  // One entry per setup: a second touch on the next bar does not trigger again
  { Scenario x=BuildLong(); x.m5.push_back(B(99.8,99.9,99.4,99.7));
    CHECK(Eval(x.m5,Htf(true),Htf(true),srv+300,o,p)==0,"second retest of same OB -> no new trade"); }
  // No lookahead: evaluating one bar earlier (before the retest) gives no trade
  { Scenario x=BuildLong(); x.m5.pop_back();
    CHECK(Eval(x.m5,Htf(true),Htf(true),srv-300,o,p)==0,"bar before retest -> nothing"); }
  // Forming HTF bar is ignored: append a forming bearish H1 bar that is not closed at decision
  { Bars h=Htf(true); Bars m5=sc.m5; Stamp(m5,300,srv); long decision=srv+300; Bars m15=Htf(true); Stamp(m15,900,decision-900);
    Stamp(h,3600,decision-3600); MqlRates f=B(125,125,80,80); f.time=decision-1800; h.push_back(f);
    CHECK(SMC_Evaluate(m5.data(),(int)m5.size(),m15.data(),(int)m15.size(),h.data(),(int)h.size(),p,o)==1,"forming H1 bar excluded from alignment"); }
  // Stop range: tiny ATR cap rejects
  { SSMCParams q=p; q.maxStopATR=0.6; CHECK(Eval(sc.m5,Htf(true),Htf(true),srv,o,q)==0 && o.reason==SMC_STOP_RANGE,"stop wider than cap -> blocked"); }
  // Mirror symmetry: negated M5/HTF -> SELL with mirrored levels
  { Bars m=Mirror(sc.m5); d=Eval(m,Htf(false),Htf(false),srv,o,p);
    CHECK(d==-1 && o.reason==SMC_OK,"mirrored setup -> SELL");
    CHECK(std::fabs(o.poolLevel+poolExp)<1e-9 && o.sweepExtreme==-98.7 && o.stopLoss>o.sweepExtreme,"short levels mirrored, stop above sweep"); }
  // Insufficient data
  { Bars m(sc.m5.begin()+60,sc.m5.end()); CHECK(Eval(m,Htf(true),Htf(true),srv,o,p)==0 && o.reason==SMC_NO_DATA,"short history -> no data"); }
}

static void TestP3Modes(){
  std::printf("[P3 modes: session pools, limit entry]\n");
  // M5 bars stamped on the NY+7 server clock. Trading day D starts 17:00 NY (= 00:00 server).
  long d0=ICT_DaysFromCivil(2025,7,14)*86400L;          // server midnight = 17:00 NY on Jul 13
  Bars b; auto add=[&](long srv,double lo,double cl){ MqlRates r=B(cl,cl+0.1,lo,cl); r.time=srv; b.push_back(r); };
  // previous trading day (server Jul 13 00:00..24:00): flat 100, one low at 99.0
  for(long t=d0-86400; t<d0; t+=300) add(t,(t==d0-86400+12*3600)?99.0:99.9,100.0);
  // current day: 17:00-19:00 NY (server 00:00-02:00) lows 99.8
  for(long t=d0; t<d0+2*3600; t+=300) add(t,99.8,100.0);
  // Asian range 19:00-24:00 NY (server 02:00-07:00): low 99.5
  for(long t=d0+2*3600; t<d0+7*3600; t+=300) add(t,(t==d0+4*3600)?99.5:99.7,100.0);
  // after 00:00 NY until 08:00 NY (server 07:00-15:00): lows 99.6
  for(long t=d0+7*3600; t<d0+15*3600; t+=300) add(t,99.6,100.0);
  int s0=(int)b.size(); double lvl=0;
  auto bar=[&](double lo,double cl){ MqlRates r=B(cl,cl+0.1,lo,cl); r.time=d0+15*3600; return r; };
  Bars x=b; x.push_back(bar(99.3,99.7));   // 08:00 NY: wick 99.3 < Asia 99.5, close back above; PDL 99.0 untouched
  CHECK(LIQ_SessionSweepAt(x.data(),s0,0,+1,SERVER_TZ_NY_PLUS7,0,lvl) && lvl==99.5,"Asian low swept -> pool 99.5");
  Bars y=b; y.push_back(bar(98.8,99.2));
  CHECK(LIQ_SessionSweepAt(y.data(),s0,0,+1,SERVER_TZ_NY_PLUS7,0,lvl) && lvl==99.0,"close 99.2: Asia not reclaimed, PDL 99.0 swept");
  Bars z=b; z[s0-3].low=99.45; { MqlRates r=B(99.7,99.8,99.3,99.7); r.time=d0+15*3600; z.push_back(r); }
  CHECK(!LIQ_SessionSweepAt(z.data(),s0,0,+1,SERVER_TZ_NY_PLUS7,0,lvl),"Asia low already taken after midnight -> not intact");
  // before 00:00 NY the Asian range is not complete -> not a pool
  Bars w(b.begin(),b.begin()+(int)((2*3600+3*3600)/300)+288); { MqlRates r=B(99.7,99.8,99.4,99.7); r.time=d0+5*3600; w.push_back(r); }
  CHECK(!LIQ_SessionSweepAt(w.data(),(int)w.size()-1,0,+1,SERVER_TZ_NY_PLUS7,0,lvl),"Asian range unusable before 00:00 NY");
  // mirrored -> previous-day HIGH sweep for shorts
  Bars m=Mirror(y);
  CHECK(LIQ_SessionSweepAt(m.data(),s0,0,-1,SERVER_TZ_NY_PLUS7,0,lvl) && lvl==-99.0,"mirror: PDH sweep");

  // Limit entry (H5): setup reported on the MSS bar close, entry = OB near edge
  SSMCParams p=TestParams(); p.entryMode=1; SSMCSetup o;
  Scenario sc=BuildLong(); Bars up(sc.m5.begin(),sc.m5.begin()+sc.mss+1);
  long srv=UTC(2025,7,15,14,55);
  int d=Eval(up,Htf(true),Htf(true),srv,o,p);
  CHECK(d==1 && o.mssBar==sc.mss && o.entryBar==sc.mss,"limit mode: BUY reported at MSS bar");
  CHECK(o.entryRef==sc.m5[sc.ob].high,"limit price = OB high");
  CHECK(Eval(sc.m5,Htf(true),Htf(true),srv,o,p)==0,"limit mode: retest bar does not re-trigger");
  // default modes unchanged
  SSMCParams q=TestParams(); CHECK(q.poolMode==0 && q.entryMode==0,"defaults = P2 behaviour");
}

int main(){
  TestCalendar(); TestDST(); TestServerModels(); TestSessions(); TestOrderBlocks(); TestLiquidity(); TestStructure(); TestEngine(); TestP3Modes();
  std::printf("\nSMC RESULT: %d passed, %d failed\n",g_pass,g_fail);
  return g_fail==0?0:1;
}
