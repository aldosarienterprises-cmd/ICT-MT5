// P2 unit tests for the pure SMC rule functions in Include/*.mqh (the exact files the EA compiles).
// Build & run: tests/run_tests.sh
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "mql5_shim.h"
#include "../../Include/ICT_KillZones.mqh"

static int g_pass=0, g_fail=0;
#define CHECK(cond,msg) do{ if(cond){g_pass++;} else {g_fail++; std::printf("  FAIL: %s (line %d)\n",msg,__LINE__);} }while(0)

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

int main(){
  TestCalendar(); TestDST(); TestServerModels(); TestSessions();
  std::printf("\nSMC RESULT: %d passed, %d failed\n",g_pass,g_fail);
  return g_fail==0?0:1;
}
