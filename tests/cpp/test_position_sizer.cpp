// Unit tests for Include/ICT_PositionSizer.mqh (the exact file the EA compiles).
// Build & run: tests/run_tests.sh
#include <cstdio>
#include <cstdlib>
#include <random>
#include <string>
#include "mql5_shim.h"
#include "../../Include/ICT_PositionSizer.mqh"

static int g_pass=0, g_fail=0;
#define CHECK(cond,msg) do{ if(cond){g_pass++;} else {g_fail++; std::printf("  FAIL: %s (line %d)\n",msg,__LINE__);} }while(0)

static const char* ReasonName(int r){
  static const char* n[]={"OK","BAD_TICK_SIZE","BAD_TICK_VALUE","BAD_CONTRACT","BAD_VOLUME_SPEC",
    "SPEC_INCONSISTENT","BAD_EQUITY","BAD_RISK_PERCENT","BAD_PRICE","SL_WRONG_SIDE","TP_WRONG_SIDE",
    "SL_TOO_CLOSE","TP_TOO_CLOSE","SPREAD_EXCEEDS_STOP","BAD_COSTS","DAILY_BUDGET","BELOW_MIN_LOT","VOLUME_LIMIT"};
  return (r>=0 && r<=17)?n[r]:"?";
}

// ---- contract specifications ----
// IC Markets XAUUSD (MT5) per public spec: 100 oz, 2 digits, tick 0.01, USD tick value 1.00,
// min 0.01, step 0.01. Max volume assumed 100 here. VERIFY on the demo with the
// Scripts/ICT_PositionSizer_Tests.mq5 spec dump before relying on it.
static SSizerSpec SpecICMarkets(){ SSizerSpec s; s.tickSize=0.01; s.tickValueLoss=1.00; s.contractSize=100; s.point=0.01;
  s.volMin=0.01; s.volMax=100; s.volStep=0.01; s.volLimit=0; s.stopsLevelPoints=0; s.sameCurrency=true; return s; }
static SSizerSpec SpecThreeDigit(){ SSizerSpec s=SpecICMarkets(); s.tickSize=0.001; s.point=0.001; s.tickValueLoss=0.10; return s; }
static SSizerSpec SpecTenOz(){ SSizerSpec s=SpecICMarkets(); s.contractSize=10; s.tickValueLoss=0.10; return s; }
static SSizerSpec SpecEURAccount(){ SSizerSpec s=SpecICMarkets(); s.tickValueLoss=0.92; s.sameCurrency=false; return s; }
static SSizerSpec SpecCoarseStep(){ SSizerSpec s=SpecICMarkets(); s.volMin=0.10; s.volStep=0.10; return s; }
static SSizerSpec SpecSmallMax(){ SSizerSpec s=SpecICMarkets(); s.volMax=5.0; return s; }

static SSizerRequest Req(bool buy,double entry,double stopDist,double equity){
  SSizerRequest q; q.isBuy=buy; q.entryPrice=entry;
  q.slPrice = buy? entry-stopDist : entry+stopDist;
  q.tpPrice = buy? entry+stopDist*3.0 : entry-stopDist*3.0;
  q.equity=equity; q.riskPercent=1.0; q.maxRiskPercent=1.0;
  q.commissionPerLotPerSide=3.50; q.slippagePrice=0.30; q.spreadPrice=0.20;
  q.dailyBudget=equity*0.02; q.existingVolume=0; return q; }

// Invariants every accepted result must satisfy.
static void CheckInvariants(const SSizerSpec& s,const SSizerRequest& q,const SSizerResult& r,const char* tag){
  char m[256];
  if(r.ok){
    std::snprintf(m,sizeof m,"%s: worst-case loss %.6f <= 1%% target %.6f",tag,r.worstCaseLoss,r.riskTarget);
    CHECK(r.worstCaseLoss<=r.riskTarget+1e-9,m);
    std::snprintf(m,sizeof m,"%s: worst-case %% <= 1.0 (%.6f)",tag,r.worstCasePct);
    CHECK(r.worstCasePct<=1.0+1e-9,m);
    double k=r.lots/s.volStep;
    std::snprintf(m,sizeof m,"%s: lots %.4f is a multiple of step %.4f",tag,r.lots,s.volStep);
    CHECK(std::fabs(k-std::round(k))<1e-6,m);
    std::snprintf(m,sizeof m,"%s: lots within [min,max]",tag);
    CHECK(r.lots>=s.volMin-1e-12 && r.lots<=s.volMax+1e-12,m);
    // tightness: one more step would breach the target (unless capped at max/limit)
    bool capped = r.lots+s.volStep>s.volMax+1e-12;
    std::snprintf(m,sizeof m,"%s: lots is the largest size within 1%%",tag);
    CHECK(capped || (r.lots+s.volStep)*r.lossPerLot>r.riskTarget-1e-9,m);
    // independent recomputation of money at risk from raw spec
    double indep = r.lots*( std::fabs(q.entryPrice-r.slPrice)/s.tickSize*s.tickValueLoss
                          + 2*q.slippagePrice/s.tickSize*s.tickValueLoss + 2*q.commissionPerLotPerSide );
    std::snprintf(m,sizeof m,"%s: independent loss recomputation matches (%.6f vs %.6f)",tag,indep,r.worstCaseLoss);
    CHECK(std::fabs(indep-r.worstCaseLoss)<1e-6,m);
  } else if(r.reason==SIZER_BELOW_MIN_LOT){
    std::snprintf(m,sizeof m,"%s: rejected min-lot really exceeds 1%% (%.4f > %.4f)",tag,s.volMin*r.lossPerLot,r.riskTarget);
    CHECK(s.volMin*r.lossPerLot>r.riskTarget,m);
  }
}

static void TableForSpec(const char* name,const SSizerSpec& s){
  std::printf("\n=== %s ===\n",name);
  std::printf("%11s %8s %8s %10s %9s %11s %9s  %s\n","equity","stop$","lots","target","lossPerLot","worstLoss","worst%","status");
  const double eq[]={500,1000,5000,10000,25000,100000,1000000};
  const double st[]={0.50,2,5,10,20,50,200};
  for(double e:eq) for(double d:st){
    SSizerRequest q=Req(true,2650.00,d,e); SSizerResult r;
    SizerCalculate(s,q,r);
    std::printf("%11.0f %8.2f %8.2f %10.2f %9.2f %11.2f %8.4f%%  %s\n",e,d,r.lots,r.riskTarget,r.lossPerLot,r.worstCaseLoss,r.worstCasePct,
      r.ok?"OK":ReasonName(r.reason));
    char tag[96]; std::snprintf(tag,sizeof tag,"%s eq=%.0f stop=%.2f",name,e,d);
    CheckInvariants(s,q,r,tag);
  }
}

static void ExpectReject(const SSizerSpec& s,const SSizerRequest& q,int reason,const char* what){
  SSizerResult r; bool ok=SizerCalculate(s,q,r);
  char m[200]; std::snprintf(m,sizeof m,"%s -> expect %s, got %s",what,ReasonName(reason),ok?"OK":ReasonName(r.reason));
  CHECK(!ok && r.reason==reason && r.lots==0.0,m);
  std::printf("  %-46s -> %-20s lots=%.2f %s\n",what,ok?"OK":ReasonName(r.reason),r.lots,(!ok && r.reason==reason)?"[pass]":"[FAIL]");
}

int main(){
  std::printf("ICT_PositionSizer unit tests\n");

  // ---------- 1. Worked example (hand calculation) ----------
  {
    std::printf("\n--- Worked example: IC Markets XAUUSD, equity $10,000, BUY @ 2650.00, SL 2630.00 ($20.00) ---\n");
    SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(true,2650.00,20.00,10000); SSizerResult r;
    SizerCalculate(s,q,r);
    std::printf("valuePerPrice  = tickValue/tickSize = 1.00/0.01 = $100 per $1 move per lot\n");
    std::printf("priceLossPerLot= 20.00 * 100           = %.2f\n",r.priceLossPerLot);
    std::printf("slipCostPerLot = 2 * 0.30 * 100        = %.2f\n",r.slipCostPerLot);
    std::printf("commPerLot     = 2 * 3.50              = %.2f\n",r.commPerLot);
    std::printf("spread $0.20 (=%.2f/lot) is inside the $20 stop distance because entry = ask\n",r.spreadCostPerLot);
    std::printf("lossPerLot     = %.2f\n",r.lossPerLot);
    std::printf("riskTarget     = 10000 * 1%%            = %.2f\n",r.riskTarget);
    std::printf("lots           = floor(100/2067/0.01)*0.01 = %.2f\n",r.lots);
    std::printf("worst-case loss= %.2f (%.4f%% of equity)  TP=%.2f (3R)\n",r.worstCaseLoss,r.worstCasePct,r.tpPrice);
    CHECK(r.ok,"worked example accepted");
    CHECK(std::fabs(r.lossPerLot-2067.0)<1e-9,"lossPerLot = 2067.00");
    CHECK(std::fabs(r.lots-0.04)<1e-12,"lots = 0.04");
    CHECK(std::fabs(r.worstCaseLoss-82.68)<1e-9,"worst-case = 82.68");
    CHECK(std::fabs(r.tpPrice-2710.00)<1e-9,"TP = 2710.00");

    // Legacy (pre-P1) EA formula for the same trade, for comparison:
    // EA pip = point (0.01) -> 2000 "pips"; RM pipValue = $10 per 0.1 -> lots = 100/(2000*10) = 0.005 -> floor 0.00 -> clamp to 0.01
    double legacyLots=std::floor(100.0/(2000*10.0)/0.01)*0.01; if(legacyLots<0.01) legacyLots=0.01;
    std::printf("LEGACY v1.02 sizing: lots=%.2f -> actual risk $%.2f = %.2f%% (should be 1%%)\n",legacyLots,legacyLots*2000.0,legacyLots*2000.0/10000*100);
    double legacy500=0.01; // $500 account clamps to min lot
    std::printf("LEGACY v1.02 sizing, $500 equity: lots=0.01 -> risk $%.2f = %.2f%%  (P1: rejected BELOW_MIN_LOT)\n",legacy500*2000.0+0.0,legacy500*2000.0/500*100);
  }

  // ---------- 2. Sell side + tick normalisation ----------
  {
    SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(false,2650.00,15.004,25000); SSizerResult r;
    SizerCalculate(s,q,r);
    CHECK(r.ok,"sell accepted");
    CHECK(std::fabs(r.slPrice-2665.00)<1e-9,"sell SL 2665.004 normalised to 2665.00");
    CHECK(r.slPrice>q.entryPrice && r.tpPrice<q.entryPrice,"sell SL above / TP below entry");
    CheckInvariants(s,q,r,"sell");
    std::printf("\nSell example: equity 25000, SELL @2650.00 SL %.2f TP %.2f -> lots %.2f, worst-case $%.2f (%.4f%%)\n",
      r.slPrice,r.tpPrice,r.lots,r.worstCaseLoss,r.worstCasePct);
  }

  // ---------- 3. Tables: balances x stop distances x specifications ----------
  TableForSpec("IC Markets XAUUSD (100oz, tick 0.01, $1.00)",SpecICMarkets());
  TableForSpec("3-digit XAUUSD (tick 0.001, $0.10)",SpecThreeDigit());
  TableForSpec("10oz contract (tick 0.01, $0.10)",SpecTenOz());
  TableForSpec("EUR account (tickValueLoss 0.92 EUR)",SpecEURAccount());
  TableForSpec("Coarse volume step (min/step 0.10)",SpecCoarseStep());
  TableForSpec("Max volume 5.00 lots",SpecSmallMax());

  // ---------- 4. Rejections ----------
  std::printf("\n--- Rejection cases ---\n");
  { SSizerSpec s=SpecICMarkets(); s.tickSize=0;      ExpectReject(s,Req(true,2650,20,10000),SIZER_BAD_TICK_SIZE,"tickSize=0"); }
  { SSizerSpec s=SpecICMarkets(); s.tickValueLoss=0; ExpectReject(s,Req(true,2650,20,10000),SIZER_BAD_TICK_VALUE,"tickValue=0"); }
  { SSizerSpec s=SpecICMarkets(); s.contractSize=0;  ExpectReject(s,Req(true,2650,20,10000),SIZER_BAD_CONTRACT,"contract=0"); }
  { SSizerSpec s=SpecICMarkets(); s.volStep=0;       ExpectReject(s,Req(true,2650,20,10000),SIZER_BAD_VOLUME_SPEC,"volStep=0"); }
  { SSizerSpec s=SpecICMarkets(); s.volMax=0.001;    ExpectReject(s,Req(true,2650,20,10000),SIZER_BAD_VOLUME_SPEC,"volMax<volMin"); }
  { SSizerSpec s=SpecICMarkets(); s.tickValueLoss=10.0; ExpectReject(s,Req(true,2650,20,10000),SIZER_SPEC_INCONSISTENT,"tickValue 10x contract*tick (USD acct)"); }
  { SSizerSpec s=SpecICMarkets(); ExpectReject(s,Req(true,2650,20,0),SIZER_BAD_EQUITY,"equity=0"); }
  { SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(true,2650,20,10000); q.riskPercent=1.5; ExpectReject(s,q,SIZER_BAD_RISK_PERCENT,"risk 1.5% > 1% cap"); }
  { SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(true,2650,20,10000); q.riskPercent=0; ExpectReject(s,q,SIZER_BAD_RISK_PERCENT,"risk 0%"); }
  { SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(true,2650,20,10000); q.slPrice=2660; ExpectReject(s,q,SIZER_SL_WRONG_SIDE,"buy SL above entry"); }
  { SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(true,2650,20,10000); q.slPrice=2650; ExpectReject(s,q,SIZER_SL_WRONG_SIDE,"SL == entry (ATR unavailable)"); }
  { SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(false,2650,20,10000); q.tpPrice=2700; ExpectReject(s,q,SIZER_TP_WRONG_SIDE,"sell TP above entry"); }
  { SSizerSpec s=SpecICMarkets(); s.stopsLevelPoints=3000; ExpectReject(s,Req(true,2650,20,10000),SIZER_SL_TOO_CLOSE,"SL inside 3000-pt stops level"); }
  { SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(true,2650,0.50,10000); q.spreadPrice=0.60; ExpectReject(s,q,SIZER_SPREAD_EXCEEDS_STOP,"spread 0.60 >= stop 0.50"); }
  { SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(true,2650,20,10000); q.slippagePrice=-1; ExpectReject(s,q,SIZER_BAD_COSTS,"negative slippage"); }
  { SSizerSpec s=SpecICMarkets(); SSizerRequest q=Req(true,2650,20,10000); q.dailyBudget=99.99; ExpectReject(s,q,SIZER_DAILY_BUDGET,"daily budget $99.99 < 1% ($100)"); }
  { SSizerSpec s=SpecICMarkets(); ExpectReject(s,Req(true,2650,20,500),SIZER_BELOW_MIN_LOT,"$500 equity, $20 stop: min lot = 4.13% risk"); }
  { SSizerSpec s=SpecICMarkets(); s.volLimit=1.0; SSizerRequest q=Req(true,2650,20,10000); q.existingVolume=1.0; ExpectReject(s,q,SIZER_VOLUME_LIMIT,"volume limit full"); }
  std::printf("  (all rejection cases checked: lots forced to 0)\n");

  // ---------- 5. Costs move risk the right way ----------
  {
    SSizerSpec s=SpecICMarkets(); SSizerRequest a=Req(true,2650,5,100000), b=a; b.commissionPerLotPerSide=0; b.slippagePrice=0;
    SSizerResult ra, rb; SizerCalculate(s,a,ra); SizerCalculate(s,b,rb);
    std::printf("\nCost sensitivity ($100k, $5 stop): with costs lots=%.2f (lossPerLot %.2f) | zero costs lots=%.2f (lossPerLot %.2f)\n",
      ra.lots,ra.lossPerLot,rb.lots,rb.lossPerLot);
    CHECK(ra.lots<rb.lots,"including commission+slippage reduces size");
    CHECK(ra.worstCaseLoss<=ra.riskTarget,"with costs still <= 1%");
    // Same trade evaluated WITHOUT costs would actually risk more than 1% once costs are paid:
    double realLossOfNoCostSize = rb.lots*ra.lossPerLot;
    std::printf("  ignoring costs would have sized %.2f lots -> real loss $%.2f = %.4f%% (> 1%%)\n",rb.lots,realLossOfNoCostSize,realLossOfNoCostSize/1000.0);
    CHECK(realLossOfNoCostSize>ra.riskTarget,"ignoring costs would breach 1%");
  }

  // ---------- 6. Randomised property test ----------
  {
    std::mt19937_64 rng(20261129);
    std::uniform_real_distribution<double> U(0,1);
    const SSizerSpec specs[]={SpecICMarkets(),SpecThreeDigit(),SpecTenOz(),SpecEURAccount(),SpecCoarseStep(),SpecSmallMax()};
    long accepted=0, minlot=0, other=0, violations=0;
    const long N=300000;
    for(long i=0;i<N;i++){
      const SSizerSpec& s=specs[i%6];
      double equity=std::exp(std::log(100.0)+U(rng)*(std::log(5e6)-std::log(100.0)));
      double stop=0.05+U(rng)*300.0;
      bool buy=U(rng)<0.5;
      SSizerRequest q=Req(buy,1500+U(rng)*3000,stop,equity);
      q.commissionPerLotPerSide=U(rng)*10; q.slippagePrice=U(rng)*1.0; q.spreadPrice=U(rng)*0.04;
      SSizerResult r; SizerCalculate(s,q,r);
      if(r.ok){ accepted++; if(r.worstCaseLoss>r.riskTarget+1e-9 || r.worstCasePct>1.0+1e-9 || r.lots<s.volMin-1e-12) violations++; }
      else if(r.reason==SIZER_BELOW_MIN_LOT){ minlot++; if(!(s.volMin*r.lossPerLot>r.riskTarget)) violations++; }
      else other++;
    }
    std::printf("\nRandom property test: %ld cases | accepted %ld | rejected below-min-lot %ld | other rejects %ld | VIOLATIONS %ld\n",
      N,accepted,minlot,other,violations);
    CHECK(violations==0,"no random case exceeds 1% or clamps up to min lot");
    CHECK(accepted>N/2,"majority of random cases sized");
  }

  std::printf("\nRESULT: %d passed, %d failed\n",g_pass,g_fail);
  return g_fail==0?0:1;
}
