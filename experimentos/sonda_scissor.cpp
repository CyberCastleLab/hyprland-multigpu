// Sonda: na cópia entre placas, o y de um retângulo de dano (linha 0 = primeira linha do buffer na
// memória) vale direto como y do glScissor num FBO feito de um dma-buf? (é o que a cópia parcial do
// Aquamarine assume). Pinta só as linhas 0..9 pelo scissor e lê a memória do buffer pelo GBM.
// Uso: sonda_scissor <placa que desenha> [placa que aloca, linear]
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <drm_fourcc.h>
#include <fcntl.h>
#include <gbm.h>
#include <unistd.h>

#include <cstdint>
#include <cstdio>
#include <vector>

int main(int argc, char** argv) {
    if (argc < 2) {
        fprintf(stderr, "uso: %s <placa que desenha> [placa que aloca, linear]\n", argv[0]);
        return 2;
    }
    const int   fd  = open(argv[1], O_RDWR | O_CLOEXEC);
    gbm_device* gbm = gbm_create_device(fd);
    if (!gbm)
        return 1;

    auto       getDisplay = (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    EGLDisplay dpy        = getDisplay(EGL_PLATFORM_GBM_KHR, gbm, nullptr);
    eglInitialize(dpy, nullptr, nullptr);
    eglBindAPI(EGL_OPENGL_ES_API);
    const EGLint ctxAttrs[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    EGLContext   ctx        = eglCreateContext(dpy, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, ctxAttrs);
    eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx);
    printf("GL: %s\n", glGetString(GL_RENDERER));

    const int W = 256, H = 128;
    gbm_device* allocGbm = argc > 2 ? gbm_create_device(open(argv[2], O_RDWR | O_CLOEXEC)) : gbm;
    gbm_bo*     bo       = argc > 2 ? gbm_bo_create_with_modifiers2(allocGbm, W, H, GBM_FORMAT_XRGB8888, (const uint64_t[]){DRM_FORMAT_MOD_LINEAR}, 1, GBM_BO_USE_RENDERING) :
                                      gbm_bo_create(gbm, W, H, GBM_FORMAT_XRGB8888, GBM_BO_USE_RENDERING);
    if (!bo) {
        puts("gbm_bo_create falhou");
        return 1;
    }
    const int    dmabuf  = gbm_bo_get_fd(bo);
    const auto   mod     = gbm_bo_get_modifier(bo);
    const EGLint attrs[] = {EGL_WIDTH,
                            W,
                            EGL_HEIGHT,
                            H,
                            EGL_LINUX_DRM_FOURCC_EXT,
                            DRM_FORMAT_XRGB8888,
                            EGL_DMA_BUF_PLANE0_FD_EXT,
                            dmabuf,
                            EGL_DMA_BUF_PLANE0_OFFSET_EXT,
                            (EGLint)gbm_bo_get_offset(bo, 0),
                            EGL_DMA_BUF_PLANE0_PITCH_EXT,
                            (EGLint)gbm_bo_get_stride(bo),
                            EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT,
                            (EGLint)(mod & 0xFFFFFFFF),
                            EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT,
                            (EGLint)(mod >> 32),
                            EGL_NONE};
    auto         createImage = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    auto         imageToRbo  = (PFNGLEGLIMAGETARGETRENDERBUFFERSTORAGEOESPROC)eglGetProcAddress("glEGLImageTargetRenderbufferStorageOES");
    EGLImageKHR  img         = createImage(dpy, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, attrs);
    if (img == EGL_NO_IMAGE_KHR) {
        puts("eglCreateImage falhou");
        return 1;
    }

    GLuint rbo = 0, fbo = 0;
    glGenRenderbuffers(1, &rbo);
    glBindRenderbuffer(GL_RENDERBUFFER, rbo);
    imageToRbo(GL_RENDERBUFFER, img);
    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rbo);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
        puts("FBO incompleto (esta placa não desenha nesse buffer)");
        return 1;
    }
    glViewport(0, 0, W, H);

    glClearColor(0, 0, 0, 1); // tudo preto
    glClear(GL_COLOR_BUFFER_BIT);
    glEnable(GL_SCISSOR_TEST); // só "y = 0..9" vermelho
    glScissor(0, 0, W, 10);
    glClearColor(1, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glDisable(GL_SCISSOR_TEST);
    glFinish();

    uint32_t stride = 0;
    void*    mapData = nullptr;
    auto*    px      = (uint8_t*)gbm_bo_map(bo, 0, 0, W, H, GBM_BO_TRANSFER_READ, &stride, &mapData);
    if (!px) {
        puts("gbm_bo_map falhou");
        return 1;
    }
    auto isRed = [&](int row) { return px[row * stride + 2] > 200 && px[row * stride + 1] < 50; }; // XRGB8888 = B,G,R,X na memória
    printf("linha 0 da memória: %s | linha 5: %s | linha %d (última): %s\n", isRed(0) ? "VERMELHA" : "preta", isRed(5) ? "VERMELHA" : "preta", H - 1,
           isRed(H - 1) ? "VERMELHA" : "preta");
    puts(isRed(0) && !isRed(H - 1) ? "=> scissor y = linha da memória: a cópia parcial NÃO precisa inverter" :
                                     (!isRed(0) && isRed(H - 1) ? "=> invertido: a cópia parcial PRECISA inverter o y" : "=> inconclusivo"));
    gbm_bo_unmap(bo, mapData);
    return 0;
}
