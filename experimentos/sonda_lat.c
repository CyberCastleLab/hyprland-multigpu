// sonda_lat: latência de ida e volta de trabalhos GL mínimos numa GPU (EGL sobre GBM, sem janela).
// uso: sonda_lat /dev/dri/renderD129
#define _GNU_SOURCE
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <gbm.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
static double now_ms(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1e3+t.tv_nsec/1e6;}
static int cmp(const void*a,const void*b){double x=*(double*)a,y=*(double*)b;return x<y?-1:x>y;}
static GLuint prog(void){
  const char*vs="attribute vec2 p;varying vec2 uv;void main(){uv=p*0.5+0.5;gl_Position=vec4(p,0.,1.);}";
  const char*fs="precision mediump float;varying vec2 uv;uniform sampler2D t;void main(){gl_FragColor=texture2D(t,uv);}";
  GLuint v=glCreateShader(GL_VERTEX_SHADER),f=glCreateShader(GL_FRAGMENT_SHADER),p=glCreateProgram();
  glShaderSource(v,1,&vs,0);glCompileShader(v);glShaderSource(f,1,&fs,0);glCompileShader(f);
  glAttachShader(p,v);glAttachShader(p,f);glBindAttribLocation(p,0,"p");glLinkProgram(p);return p;}
int main(int c,char**v){
  int fd=open(c>1?v[1]:"/dev/dri/renderD129",O_RDWR);struct gbm_device*g=gbm_create_device(fd);
  EGLDisplay d=eglGetPlatformDisplay(EGL_PLATFORM_GBM_KHR,g,0);if(!eglInitialize(d,0,0)){puts("egl init falhou");return 1;}
  eglBindAPI(EGL_OPENGL_ES_API);EGLint ca[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
  EGLConfig cfg;EGLint n;EGLint at[]={EGL_SURFACE_TYPE,0,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,EGL_NONE};eglChooseConfig(d,at,&cfg,1,&n);
  EGLContext x=eglCreateContext(d,n?cfg:EGL_NO_CONFIG_KHR,EGL_NO_CONTEXT,ca);
  if(!eglMakeCurrent(d,EGL_NO_SURFACE,EGL_NO_SURFACE,x)){puts("makecurrent falhou");return 1;}
  printf("GPU: %s\n",glGetString(GL_RENDERER));
  const int W=3840,H=2160;GLuint tex[2],fb;glGenTextures(2,tex);
  for(int i=0;i<2;i++){glBindTexture(GL_TEXTURE_2D,tex[i]);glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA,W,H,0,GL_RGBA,GL_UNSIGNED_BYTE,0);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_LINEAR);glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);}
  glGenFramebuffers(1,&fb);glBindFramebuffer(GL_FRAMEBUFFER,fb);glFramebufferTexture2D(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_TEXTURE_2D,tex[0],0);
  GLuint p=prog();glUseProgram(p);static const float q[]={-1,-1,1,-1,-1,1,1,1};glVertexAttribPointer(0,2,GL_FLOAT,0,0,q);glEnableVertexAttribArray(0);
  glBindTexture(GL_TEXTURE_2D,tex[1]);glViewport(0,0,W,H);glClearColor(.1,.2,.3,1);glClear(GL_COLOR_BUFFER_BIT);glFinish();
  const double gaps[]={0,8.34,16.7,50};const char*work[]={"vazio (so glFinish de 1 clear 64x64)","composicao 4K (1 quad texturizado 3840x2160)"};
  for(int wk=0;wk<2;wk++)for(int gi=0;gi<4;gi++){
    enum{N=120};double s[N];
    for(int i=0;i<N;i++){
      if(gaps[gi]>0)usleep((useconds_t)(gaps[gi]*1000));
      double t0=now_ms();
      if(wk==0){glEnable(GL_SCISSOR_TEST);glScissor(0,0,64,64);glClear(GL_COLOR_BUFFER_BIT);glDisable(GL_SCISSOR_TEST);}
      else glDrawArrays(GL_TRIANGLE_STRIP,0,4);
      glFinish();s[i]=now_ms()-t0;}
    qsort(s,N,sizeof(double),cmp);
    printf("%-46s intervalo %5.1f ms: mediana %6.2f  p90 %6.2f  max %6.2f ms\n",work[wk],gaps[gi],s[N/2],s[N*9/10],s[N-1]);fflush(stdout);}
  return 0;}
