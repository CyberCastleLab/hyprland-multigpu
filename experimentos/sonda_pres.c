// sonda_pres: cliente Wayland SHM mínimo que mede, por quadro, callback -> commit -> apresentação.
// uso: sonda_pres [quadros=600] [atraso_ms_antes_do_commit=0] [lado=256]
#define _GNU_SOURCE
#include <wayland-client.h>
#include "xdg-shell-client.h"
#include "presentation-time-client.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <stdint.h>
static struct wl_compositor*comp;static struct wl_shm*shm;static struct xdg_wm_base*wm;static struct wp_presentation*pres;
static struct wl_surface*surf;static struct wl_buffer*buf[2];static uint32_t*px[2];static int SIDE=256,configured=0,running=1;
static int total=600,sent=0,got=0,disc=0;static double delay_ms=0;static clockid_t clk=CLOCK_MONOTONIC;
static double now_ms(void){struct timespec t;clock_gettime(clk,&t);return t.tv_sec*1e3+t.tv_nsec/1e6;}
struct rec{double t_cb,t_commit;};
static double c2p[8192],f2c[8192],ival[8192];static int n_c2p=0,n_iv=0;static double last_p=0;static uint64_t last_seq=0;static int hist[6];static char seqs[8192];static int nseq=0;static double c2ps[8192];static double refresh_ms=0;
static void submit(void);static double t_cb_cur=0;static int MODE=0;
static void fb_sync(void*d,struct wp_presentation_feedback*f,struct wl_output*o){}
static void fb_presented(void*d,struct wp_presentation_feedback*f,uint32_t sh,uint32_t sl,uint32_t ns,uint32_t refresh,uint32_t seqh,uint32_t seql,uint32_t flags){
  struct rec*r=d;double tp=(((uint64_t)sh<<32)|sl)*1e3+ns/1e6;uint64_t seq=((uint64_t)seqh<<32)|seql;refresh_ms=refresh/1e6;
  if(n_c2p<8192){c2p[n_c2p]=tp-r->t_commit;f2c[n_c2p]=r->t_commit-r->t_cb;n_c2p++;}
  if(last_p>0){double dv=tp-last_p;if(n_iv<8192)ival[n_iv++]=dv;int k=refresh_ms>0?(int)(dv/refresh_ms+0.5):0;if(k<1)k=1;if(k>5)k=5;hist[k]++;if(nseq<8000){c2ps[nseq]=tp-r->t_commit;seqs[nseq++]='0'+k;}}
  last_p=tp;last_seq=seq;got++;free(r);wp_presentation_feedback_destroy(f);if(got+disc>=total)running=0;else if(MODE==1){t_cb_cur=now_ms();submit();}}
static void fb_discarded(void*d,struct wp_presentation_feedback*f){disc++;free(d);wp_presentation_feedback_destroy(f);if(got+disc>=total)running=0;else if(MODE==1){t_cb_cur=now_ms();submit();}}
static const struct wp_presentation_feedback_listener fbl={fb_sync,fb_presented,fb_discarded};

static void frame_done(void*d,struct wl_callback*cb,uint32_t t){wl_callback_destroy(cb);if(MODE==0){t_cb_cur=now_ms();submit();}}
static const struct wl_callback_listener cbl={frame_done};
static void submit(void){
  if(sent>=total)return;
  int i=sent&1;uint32_t c=0xff000000|((sent*7)&0xff)<<16|((sent*3)&0xff)<<8|(i?0xff:0x20);for(int k=0;k<SIDE*SIDE;k++)px[i][k]=c;
  if(delay_ms>0)usleep((useconds_t)(delay_ms*1000));
  struct rec*r=malloc(sizeof*r);r->t_cb=t_cb_cur?t_cb_cur:now_ms();
  wl_surface_attach(surf,buf[i],0,0);wl_surface_damage_buffer(surf,0,0,SIDE,SIDE);
  if(!getenv("NOFRAME"))wl_callback_add_listener(wl_surface_frame(surf),&cbl,0);
  wp_presentation_feedback_add_listener(wp_presentation_feedback(pres,surf),&fbl,r);
  r->t_commit=now_ms();wl_surface_commit(surf);sent++;}
static void xs_conf(void*d,struct xdg_surface*s,uint32_t serial){xdg_surface_ack_configure(s,serial);configured=1;}
static const struct xdg_surface_listener xsl={xs_conf};
static void tl_conf(void*d,struct xdg_toplevel*t,int32_t w,int32_t h,struct wl_array*st){}
static void tl_close(void*d,struct xdg_toplevel*t){running=0;}
static const struct xdg_toplevel_listener tll={tl_conf,tl_close};
static void wm_ping(void*d,struct xdg_wm_base*b,uint32_t s){xdg_wm_base_pong(b,s);}
static const struct xdg_wm_base_listener wml={wm_ping};
static void pr_clock(void*d,struct wp_presentation*p,uint32_t id){clk=id;}
static const struct wp_presentation_listener prl={pr_clock};
static void reg_global(void*d,struct wl_registry*r,uint32_t n,const char*i,uint32_t v){
  if(!strcmp(i,"wl_compositor"))comp=wl_registry_bind(r,n,&wl_compositor_interface,4);
  else if(!strcmp(i,"wl_shm"))shm=wl_registry_bind(r,n,&wl_shm_interface,1);
  else if(!strcmp(i,"xdg_wm_base")){wm=wl_registry_bind(r,n,&xdg_wm_base_interface,1);xdg_wm_base_add_listener(wm,&wml,0);}
  else if(!strcmp(i,"wp_presentation")){pres=wl_registry_bind(r,n,&wp_presentation_interface,1);wp_presentation_add_listener(pres,&prl,0);}}
static void reg_rm(void*d,struct wl_registry*r,uint32_t n){}
static const struct wl_registry_listener rl={reg_global,reg_rm};
static int cmp(const void*a,const void*b){double x=*(double*)a,y=*(double*)b;return x<y?-1:x>y;}
static void stat(const char*n,double*a,int c){if(!c)return;qsort(a,c,sizeof(double),cmp);printf("  %-34s mediana %6.2f  p10 %6.2f  p90 %6.2f  max %6.2f ms\n",n,a[c/2],a[c/10],a[c*9/10],a[c-1]);}
int main(int ac,char**av){
  if(ac>1)total=atoi(av[1]);if(ac>2)delay_ms=atof(av[2]);if(ac>3)SIDE=atoi(av[3]);if(ac>4)MODE=atoi(av[4]);
  struct wl_display*d=wl_display_connect(0);if(!d){puts("sem wayland");return 1;}
  struct wl_registry*r=wl_display_get_registry(d);wl_registry_add_listener(r,&rl,0);wl_display_roundtrip(d);wl_display_roundtrip(d);
  if(!comp||!shm||!wm||!pres){puts("faltam globais");return 1;}
  int sz=SIDE*SIDE*4;int fd=memfd_create("sonda",0);ftruncate(fd,sz*2);void*m=mmap(0,sz*2,PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
  struct wl_shm_pool*pool=wl_shm_create_pool(shm,fd,sz*2);
  for(int i=0;i<2;i++){buf[i]=wl_shm_pool_create_buffer(pool,i*sz,SIDE,SIDE,SIDE*4,WL_SHM_FORMAT_XRGB8888);px[i]=(uint32_t*)((char*)m+i*sz);}
  surf=wl_compositor_create_surface(comp);struct xdg_surface*xs=xdg_wm_base_get_xdg_surface(wm,surf);xdg_surface_add_listener(xs,&xsl,0);
  struct xdg_toplevel*tl=xdg_surface_get_toplevel(xs);xdg_toplevel_add_listener(tl,&tll,0);xdg_toplevel_set_title(tl,"sonda_pres");xdg_toplevel_set_app_id(tl,"sonda_pres");
  wl_surface_commit(surf);while(!configured)wl_display_dispatch(d);
  submit();while(running&&wl_display_dispatch(d)!=-1){}
  printf("quadros enviados %d, apresentados %d, descartados %d, periodo informado %.3f ms, atraso do cliente %.1f ms, lado %d\n",sent,got,disc,refresh_ms,delay_ms,SIDE);
  int tot=0;for(int k=1;k<=5;k++)tot+=hist[k];
  printf("  intervalo entre apresentacoes: 1 vblank %d (%.0f%%), 2 vblanks %d (%.0f%%), 3 %d, 4 %d, 5+ %d\n",hist[1],100.0*hist[1]/(tot?tot:1),hist[2],100.0*hist[2]/(tot?tot:1),hist[3],hist[4],hist[5]);
  stat("callback -> commit (cliente)",f2c,n_c2p);stat("commit -> na tela (compositor)",c2p,n_c2p);stat("intervalo entre apresentacoes",ival,n_iv);
  if(getenv("SEQ")){seqs[nseq]=0;printf("  seq: %s\n",seqs);printf("  c2p dos duplos:");for(int i=0;i<nseq;i++)if(seqs[i]>='2')printf(" %.1f",c2ps[i]);printf("\n");}
  return 0;}
