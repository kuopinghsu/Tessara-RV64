// Random and corner-case comparison of lv_fpu with Berkeley SoftFloat
// (RISC-V specialisation, taken from the Spike installation).
#include "Vfpu_tb.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <vector>
#include <map>
extern "C" {
#include "softfloat/softfloat.h"
uint_fast16_t f32_classify(float32_t); uint_fast16_t f64_classify(float64_t);
float32_t f32_min(float32_t,float32_t); float32_t f32_max(float32_t,float32_t);
float64_t f64_min(float64_t,float64_t); float64_t f64_max(float64_t,float64_t);
}
enum { ADD,SUB,MUL,MADD,MSUB,NMSUB,NMADD,DIV,SQRT,SGNJ,SGNJN,SGNJX,MIN,MAX,LE,LT,EQ,CLASS,MVXF,MVFX,
       F2W,F2WU,F2L,F2LU,W2F,WU2F,L2F,LU2F,F2F, MINM,MAXM,LEQ,LTQ,RND,RNDX,F2MOD,LI,LI1,LI2,LI3, MVXH,MVHX, H2F=45,F2H, NOPS };
static const char* nm[NOPS]={"add","sub","mul","madd","msub","nmsub","nmadd","div","sqrt","sgnj","sgnjn","sgnjx","min","max","le","lt","eq",
 "class","mvxf","mvfx","f2w","f2wu","f2l","f2lu","w2f","wu2f","l2f","lu2f","f2f","minm","maxm","leq","ltq","round","roundnx","cvtmod","li0","li8","li16","li24",
 "mvxh","mvhx",0,0,0,"h2f","f2h"};
static uint64_t s[2]={0x9E3779B97F4A7C15ull,0xD1B54A32D192ED03ull};
static uint64_t rnd(){ uint64_t a=s[0],b=s[1]; s[0]=b; a^=a<<23; s[1]=a^b^(a>>17)^(b>>26); return s[1]+b; }
static uint64_t box(uint32_t x){ return 0xffffffff00000000ull|x; }
static float32_t F(uint64_t x){ float32_t r; r.v=((x>>32)==0xffffffffu)?(uint32_t)x:0x7fc00000u; return r; }
static float64_t D(uint64_t x){ float64_t r; r.v=x; return r; }
static uint64_t boxh(uint32_t x){ return 0xffffffffffff0000ull|x; }
static float16_t H(uint64_t x){ float16_t r; r.v=((x>>16)==0xffffffffffffull)?(uint16_t)x:0x7e00u; return r; }
static uint64_t gen(int d){   // a number in single (0), double (1) or half precision (2); in rare cases not boxed correctly
  int E=d==2?5:d?11:8,M=d==2?10:d?52:23; uint64_t mm=(1ull<<M)-1, em=(1ull<<E)-1, e,m, r=rnd();
  uint64_t t=rnd();
  switch(t%8){
    case 0: e=(uint64_t[]){0,1,2,em,em-1,em>>1,(em>>1)+1,(em>>1)-1}[(t>>8)%8]; break;
    case 1: case 2: case 3: e=(em>>1)-M-4+(t>>8)%(2*M+8); break;
    case 4: e=(t>>8)%(M+4); break;
    default: e=(t>>8)&em; }
  t=rnd();
  switch(t%8){
    case 0: m=0; break; case 1: m=mm; break;
    case 2: m=1ull<<((t>>8)%M); break;
    case 3: m=(mm<<((t>>8)%M))&mm; break;
    case 4: m=mm>>((t>>8)%M); break;
    case 5: m=((1ull<<((t>>8)%M))^(1ull<<((t>>20)%M)))&mm; break;
    default: m=rnd()&mm; }
  uint64_t v=((r&1)<<(E+M))|(e<<M)|m;
  if(!d){ v=box((uint32_t)v); if((r>>8)%200==0) v=rnd(); }
  if(d==2){ v=boxh((uint32_t)v); if((r>>8)%50==0) v^=1ull<<(16+(r>>20)%48); }
  return v;
}
// Operands for the conversion to half precision: the half h, or one, two or three quarters of the way to the next one, and k units
// in the last place of the wide format beside it.  This has every case of rounding, overflow and underflow.
static uint64_t edge(bool d,uint32_t h,int quarter,int k){
  auto val=[](uint32_t m){ union{double x; uint64_t u;} r; float16_t x; x.v=(uint16_t)m; r.u=f16_to_f64(x).v; return m==0x7c00?65536.0:r.x; };
  uint32_t m=h&0x7fff; uint64_t s=h>>15&1,v; union{double x; uint64_t u;} a; union{float x; uint32_t u;} b;
  a.x=(val(m)*(4-quarter)+val(m+1)*quarter)/4; b.x=(float)a.x;                                                              // exact
  if(m>=0x7c00){ a.u=0x7ffull<<52|(uint64_t)(m&0x3ff)<<42; b.u=0xffu<<23|(m&0x3ff)<<13; if(k<0) k=0; }                     // infinite, NaN
  v=(d?a.u:b.u)+k; return d?(v&~(1ull<<63))|s<<63:box((uint32_t)(v&0x7fffffff)|(uint32_t)s<<31);
}
static uint64_t geni(){ uint64_t t=rnd(),r=rnd(); switch(t%6){ case 0: return r>>((t>>8)&63); case 1: return -(r>>((t>>8)&63)); case 2: return 1ull<<((t>>8)&63);
  case 3: return (1ull<<((t>>8)&63))-1; case 4: return (uint64_t[]){0,1,~0ull,0x80000000ull,0x7fffffffull,0xffffffffull,1ull<<63,~(1ull<<63)}[(t>>8)&7]; default: return r; } }
struct Q{ int op; bool d; int rm; uint64_t a,b,c,ia; };
// Zfa, which SoftFloat does not have: the constants of fli, and fcvtmod.w.d
static double lival(int n){ static const double t[32]={-1,0,0x1p-16,0x1p-15,0x1p-8,0x1p-7,.0625,.125,.25,.3125,.375,.4375,.5,.625,.75,.875,1,1.25,1.5,1.75,2,2.5,3,4,8,16,128,256,32768,65536,0,0}; return t[n]; }
static uint64_t li(bool d,int n){ if(n==1) return d?1ull<<52:box(1u<<23); if(n==30) return d?0x7ffull<<52:box(0xffu<<23); if(n==31) return d?0xfffull<<51:box(0x1ffu<<22);
  union{double x; uint64_t u;} a; union{float x; uint32_t u;} b; a.x=lival(n); b.x=(float)a.x; return d?a.u:box(b.u); }
static uint64_t cvtmod(uint64_t a){ int e=(int)(a>>52&0x7ff)-1075; uint64_t m=(a&((1ull<<52)-1))|(1ull<<52);
  if(e<=-1075||e==0x7ff-1075){ if(e==0x7ff-1075||(a<<1)) softfloat_exceptionFlags|=e<0?1:16; return 0; }   // zero, subnormal, infinite, NaN
  uint64_t v; bool nx=false,ov;
  if(e<0){ v=e>-64?m>>-e:0; nx=e>-64?(m<<(64+e))!=0:true; ov=v>0x7fffffffull+(a>>63); } else { v=e<32?m<<e:0; ov=true; }
  softfloat_exceptionFlags|=ov?16:nx?1:0; return (int64_t)(int32_t)(a>>63?-v:v); }
// Zfhmin completely: number i of a list with all 65536 halves for the widening conversions and the moves, every wrong bit in the box,
// and edge() of all halves for the narrowing conversions in each rounding mode
static const long HW=65536*2*5, HM=65536*2, HB=48*64*2, HN=65536l*2*5*12, HALL=HW+HM+HB+HN;
static Q half(long i){
  Q q; q.d=i&1; q.rm=(int)(i/2%5); q.b=rnd(); q.c=rnd(); q.ia=rnd(); q.op=H2F;
  if(i<HW){ q.a=boxh((uint32_t)(i/10)); return q; } i-=HW;
  if(i<HM){ q.op=i&1?MVHX:MVXH; q.d=false; q.a=(rnd()<<16)|i/2; q.ia=(rnd()<<16)|i/2; return q; } i-=HM;
  if(i<HB){ q.a=boxh((uint32_t)(i/96*0x3ff+0x1000&0xffff))^(1ull<<(16+i/2%48)); return q; } i-=HB;
  q.op=F2H; i/=10; q.a=edge(q.d,(uint32_t)(i/12),(int)(i%4),(int)(i/4%3)-1); return q;
}
static void ref(const Q&q,uint64_t&y,int&f){
  softfloat_exceptionFlags=0; softfloat_roundingMode=q.rm; int rm=q.rm;
  const uint32_t S=0x80000000u; const uint64_t T=1ull<<63;
  float32_t a=F(q.a),b=F(q.b),c=F(q.c); float64_t A=D(q.a),B=D(q.b),C=D(q.c); float32_t r; float64_t R; float32_t n; float64_t N;
  switch(q.op){
    case MVXH: y=(int64_t)(int16_t)q.a; f=0; return; case MVHX: y=boxh((uint16_t)q.ia); f=0; return;
    case H2F: y=q.d?f16_to_f64(H(q.a)).v:box(f16_to_f32(H(q.a)).v); f=softfloat_exceptionFlags; return;
    case F2H: y=boxh(q.d?f64_to_f16(A).v:f32_to_f16(a).v); f=softfloat_exceptionFlags; return;
  }
#define RS(x) { r=x; y=box(r.v); break; }
#define RD(x) { R=x; y=R.v; break; }
  if(!q.d) switch(q.op){
    case ADD: RS(f32_add(a,b)) case SUB: RS(f32_sub(a,b)) case MUL: RS(f32_mul(a,b))
    case MADD: RS(f32_mulAdd(a,b,c)) case MSUB: n.v=c.v^S; RS(f32_mulAdd(a,b,n))
    case NMSUB: n.v=a.v^S; RS(f32_mulAdd(n,b,c)) case NMADD: n.v=a.v^S; c.v^=S; RS(f32_mulAdd(n,b,c))
    case DIV: RS(f32_div(a,b)) case SQRT: RS(f32_sqrt(a))
    case SGNJ: y=box((a.v&~S)|(b.v&S)); break; case SGNJN: y=box((a.v&~S)|(~b.v&S)); break; case SGNJX: y=box(a.v^(b.v&S)); break;
    case MIN: case MAX: { bool lt; bool nan=false; lt=(q.op==MIN)?(f32_lt_quiet(a,b)||(f32_eq(a,b)&&(a.v&S))):(f32_lt_quiet(b,a)||(f32_eq(b,a)&&(b.v&S)));
      bool an=(a.v&0x7fffffff)>0x7f800000,bn=(b.v&0x7fffffff)>0x7f800000; (void)nan;
      y=(an&&bn)?box(0x7fc00000):box((lt||bn)?a.v:b.v); break; }
    case MINM: case MAXM: { bool lt=(q.op==MINM)?(f32_lt_quiet(a,b)||(f32_eq(a,b)&&(a.v&S))):(f32_lt_quiet(b,a)||(f32_eq(b,a)&&(b.v&S)));
      y=(a.v&0x7fffffff)>0x7f800000||(b.v&0x7fffffff)>0x7f800000?box(0x7fc00000):box(lt?a.v:b.v); break; }
    case LEQ: y=f32_le_quiet(a,b); break; case LTQ: y=f32_lt_quiet(a,b); break; case RND: RS(f32_roundToInt(a,rm,false)) case RNDX: RS(f32_roundToInt(a,rm,true))
    case LI: case LI1: case LI2: case LI3: y=li(false,8*(q.op-LI)+rm); break;
    case LE: y=f32_le(a,b); break; case LT: y=f32_lt(a,b); break; case EQ: y=f32_eq(a,b); break; case CLASS: y=f32_classify(a); break;
    case MVXF: y=(int64_t)(int32_t)q.a; break; case MVFX: y=box((uint32_t)q.ia); break;
    case F2W: y=(int64_t)(int32_t)f32_to_i32(a,rm,true); break; case F2WU: y=(int64_t)(int32_t)f32_to_ui32(a,rm,true); break;
    case F2L: y=f32_to_i64(a,rm,true); break; case F2LU: y=f32_to_ui64(a,rm,true); break;
    case W2F: RS(i32_to_f32((int32_t)q.ia)) case WU2F: RS(ui32_to_f32((uint32_t)q.ia)) case L2F: RS(i64_to_f32((int64_t)q.ia)) case LU2F: RS(ui64_to_f32(q.ia))
    case F2F: RS(f64_to_f32(A))
  } else switch(q.op){
    case ADD: RD(f64_add(A,B)) case SUB: RD(f64_sub(A,B)) case MUL: RD(f64_mul(A,B))
    case MADD: RD(f64_mulAdd(A,B,C)) case MSUB: N.v=C.v^T; RD(f64_mulAdd(A,B,N))
    case NMSUB: N.v=A.v^T; RD(f64_mulAdd(N,B,C)) case NMADD: N.v=A.v^T; C.v^=T; RD(f64_mulAdd(N,B,C))
    case DIV: RD(f64_div(A,B)) case SQRT: RD(f64_sqrt(A))
    case SGNJ: y=(A.v&~T)|(B.v&T); break; case SGNJN: y=(A.v&~T)|(~B.v&T); break; case SGNJX: y=A.v^(B.v&T); break;
    case MIN: case MAX: { bool lt=(q.op==MIN)?(f64_lt_quiet(A,B)||(f64_eq(A,B)&&(A.v&T))):(f64_lt_quiet(B,A)||(f64_eq(B,A)&&(B.v&T)));
      bool an=(A.v&~T)>0x7ff0000000000000ull,bn=(B.v&~T)>0x7ff0000000000000ull; y=(an&&bn)?0x7ff8000000000000ull:((lt||bn)?A.v:B.v); break; }
    case MINM: case MAXM: { bool lt=(q.op==MINM)?(f64_lt_quiet(A,B)||(f64_eq(A,B)&&(A.v&T))):(f64_lt_quiet(B,A)||(f64_eq(B,A)&&(B.v&T)));
      y=(A.v&~T)>0x7ff0000000000000ull||(B.v&~T)>0x7ff0000000000000ull?0x7ff8000000000000ull:lt?A.v:B.v; break; }
    case LEQ: y=f64_le_quiet(A,B); break; case LTQ: y=f64_lt_quiet(A,B); break; case RND: RD(f64_roundToInt(A,rm,false)) case RNDX: RD(f64_roundToInt(A,rm,true))
    case LI: case LI1: case LI2: case LI3: y=li(true,8*(q.op-LI)+rm); break; case F2MOD: y=cvtmod(q.a); break;
    case LE: y=f64_le(A,B); break; case LT: y=f64_lt(A,B); break; case EQ: y=f64_eq(A,B); break; case CLASS: y=f64_classify(A); break;
    case MVXF: y=q.a; break; case MVFX: y=q.ia; break;
    case F2W: y=(int64_t)(int32_t)f64_to_i32(A,rm,true); break; case F2WU: y=(int64_t)(int32_t)f64_to_ui32(A,rm,true); break;
    case F2L: y=f64_to_i64(A,rm,true); break; case F2LU: y=f64_to_ui64(A,rm,true); break;
    case W2F: RD(i32_to_f64((int32_t)q.ia)) case WU2F: RD(ui32_to_f64((uint32_t)q.ia)) case L2F: RD(i64_to_f64((int64_t)q.ia)) case LU2F: RD(ui64_to_f64(q.ia))
    case F2F: RD(f32_to_f64(a))
  }
  f=softfloat_exceptionFlags;
}
int main(int argc,char**argv){
  long N=argc>1?atol(argv[1]):2000000; Verilated::commandArgs(argc,argv);
  auto*t=new Vfpu_tb; t->clk=0;t->rst_n=0;t->req=0;t->take=0;t->kill=0; auto tick=[&]{t->clk=1;t->eval();t->clk=0;t->eval();};
  t->eval();tick();tick();t->rst_n=1;t->eval();
  struct R{bool v=false;Q q;}; R pipe[32]; long bad=0,n=0; std::map<int,long> cnt,err; bool dact=false; Q dq; long dcy=0; std::map<int,std::pair<long,long>> dl;
  long cyc=0, hi=0; Q hq=half(0);
  while(n<HALL+N && bad<25){
    // drive a request for this cycle: first the list of Zfhmin, then random ones
    Q q; do q.op=rnd()%NOPS; while(!nm[q.op]); q.d=rnd()&1; q.rm=rnd()%5; if(q.op>=LI&&q.op<=LI3) q.rm=rnd()%8; if(q.op==F2MOD){ q.rm=1; q.d=true; }
    if(q.op==MVXH||q.op==MVHX) q.d=false;
    q.a=gen(q.op==H2F?2:q.op==F2F?!q.d:q.d);q.b=gen(q.d);q.c=gen(q.d);q.ia=geni();
    if(q.op==F2H&&rnd()%2) q.a=edge(q.d,rnd()&0xffff,rnd()%4,(int)(rnd()%5)-2);
    if(hi<HALL) q=hq;
    else if(rnd()%4==0) q.b=q.a^((rnd()&1)<<(q.d?63:31)); else if(rnd()%8==0) q.b=q.a+(rnd()%5)-2;
    if(hi>=HALL && rnd()%4==0 && q.op>=MADD&&q.op<=NMADD){ int f; Q p=q; p.op=MUL; uint64_t y; ref(p,y,f); q.c=y^((rnd()&1)<<(q.d?63:31)); if(rnd()&1) q.c+=(rnd()%5)-2; }
    t->op=q.op;t->fmt=q.d;t->rm=q.rm;t->a=q.a;t->b=q.b;t->c=q.c;t->ia=q.ia;t->req=0;t->take=0;t->kill=0; t->eval();
    bool isd=t->cls==3; int L=t->lat;
    if(isd){ if(!dact){ t->req=1; dact=true; dq=q; dcy=cyc; } }
    else if(!pipe[L-1].v){ t->req=1; pipe[L-1].v=true; pipe[L-1].q=q; if(hi<HALL&&++hi<HALL) hq=half(hi); }
    t->eval();
    auto chk=[&](const Q&k,uint64_t y,int f){ uint64_t ry;int rf; ref(k,ry,rf); n++; int id=k.op*2+k.d; cnt[id]++; if(ry!=y||rf!=f){ err[id]++; bad++;
        printf("FAIL %s.%c rm=%d a=%016llx b=%016llx c=%016llx i=%016llx got %016llx/%02x want %016llx/%02x\n",nm[k.op],k.d?'d':'s',k.rm,(unsigned long long)k.a,(unsigned long long)k.b,(unsigned long long)k.c,(unsigned long long)k.ia,(unsigned long long)y,f,(unsigned long long)ry,rf);} };
    if(pipe[0].v) chk(pipe[0].q,t->y,t->f);
    if(dact && dcy!=cyc && t->done && rnd()%3){ chk(dq,t->dy,t->df); t->take=1; dact=false; auto&p=dl[dq.op*2+dq.d]; if(cyc-dcy>p.first)p.first=cyc-dcy; t->eval(); }
    else if(dact && dcy!=cyc && rnd()%200==0){ t->kill=1; dact=false; t->eval(); }
    for(int i=0;i<31;i++) pipe[i]=pipe[i+1]; pipe[31].v=false;
    tick(); cyc++;
  }
  printf("%ld results checked in %ld cycles, %ld mismatches\n",n,cyc,bad);
  for(auto&k:err) printf("  %s.%c: %ld of %ld\n",nm[k.first/2],k.first&1?'d':'s',k.second,cnt[k.first]);
  if(!bad) { long mn=1l<<60; for(auto&k:cnt) if(k.second<mn) mn=k.second; printf("%zu operation/format pairs, at least %ld results each\n",cnt.size(),mn); }
  return bad!=0;
}
