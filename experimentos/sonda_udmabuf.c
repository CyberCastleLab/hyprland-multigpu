#define _GNU_SOURCE
#include <drm_fourcc.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <fcntl.h>
#include <gbm.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <linux/memfd.h>
#include <linux/udmabuf.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

int main(void) {
    const int W = 3840, H = 2160;
    const size_t STRIDE = (size_t)W * 4;
    const size_t SIZE   = STRIDE * H;

    int mfd = memfd_create("sonda_udmabuf", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (mfd < 0) { perror("memfd_create"); return 1; }
    if (ftruncate(mfd, SIZE) < 0) { perror("ftruncate"); return 1; }
    if (fcntl(mfd, F_ADD_SEALS, F_SEAL_SHRINK) < 0) { perror("F_SEAL_SHRINK"); return 1; }

    uint32_t* px = mmap(NULL, SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, mfd, 0);
    if (px == MAP_FAILED) { perror("mmap"); return 1; }
    for (size_t i = 0; i < (size_t)W * H; ++i)
        px[i] = 0xFF336699u; // ARGB8888: A=FF, R=33, G=66, B=99

    int ufd = open("/dev/udmabuf", O_RDWR);
    if (ufd < 0) { perror("open /dev/udmabuf"); return 1; }

    double t0 = now_ms();
    struct udmabuf_create create = { .memfd = (uint32_t)mfd, .flags = UDMABUF_FLAGS_CLOEXEC, .offset = 0, .size = SIZE };
    int dmabuf_fd = ioctl(ufd, UDMABUF_CREATE, &create);
    double t_udmabuf = now_ms() - t0;
    if (dmabuf_fd < 0) { perror("UDMABUF_CREATE"); return 1; }
    printf("UDMABUF_CREATE 4K (33MB) OK: fd=%d in %.3f ms\n", dmabuf_fd, t_udmabuf);

    int rfd = open("/dev/dri/renderD128", O_RDWR);
    if (rfd < 0) { perror("open renderD128"); return 1; }
    struct gbm_device* gbm = gbm_create_device(rfd);
    PFNEGLGETPLATFORMDISPLAYEXTPROC getPlatformDisplay = (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    EGLDisplay dpy = getPlatformDisplay(EGL_PLATFORM_GBM_KHR, gbm, NULL);
    if (!eglInitialize(dpy, NULL, NULL)) { printf("eglInitialize failed\n"); return 1; }
    eglBindAPI(EGL_OPENGL_ES_API);
    EGLint cfgAttribs[] = { EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_NONE };
    EGLConfig cfg; EGLint ncfg = 0;
    eglChooseConfig(dpy, cfgAttribs, &cfg, 1, &ncfg);
    EGLint ctxAttribs[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctxAttribs);
    eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx);

    printf("GL_RENDERER: %s\n", (const char*)glGetString(GL_RENDERER));

    PFNEGLCREATEIMAGEKHRPROC createImage = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    PFNEGLDESTROYIMAGEKHRPROC destroyImage = (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
    PFNGLEGLIMAGETARGETTEXTURE2DOESPROC imgTex2D = (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");

    EGLint attribs[] = {
        EGL_WIDTH, W,
        EGL_HEIGHT, H,
        EGL_LINUX_DRM_FOURCC_EXT, DRM_FORMAT_ARGB8888,
        EGL_DMA_BUF_PLANE0_FD_EXT, dmabuf_fd,
        EGL_DMA_BUF_PLANE0_OFFSET_EXT, 0,
        EGL_DMA_BUF_PLANE0_PITCH_EXT, (EGLint)STRIDE,
        EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, 0,
        EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, 0,
        EGL_NONE
    };

    double t1 = now_ms();
    EGLImageKHR img = createImage(dpy, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, attribs);
    double t_img = now_ms() - t1;
    if (!img) {
        printf("eglCreateImageKHR FAILED: 0x%x\n", eglGetError());
        return 2;
    }

    GLuint tex = 0, fb = 0;
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);
    imgTex2D(GL_TEXTURE_2D, img);
    GLenum err = glGetError();
    printf("eglCreateImageKHR + glEGLImageTargetTexture2DOES OK in %.3f ms (glErr=0x%x)\n", t_img, err);

    // Read back 1 pixel via FBO to verify actual pixel content
    glGenFramebuffers(1, &fb);
    glBindFramebuffer(GL_FRAMEBUFFER, fb);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
    GLenum fbst = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    uint8_t sample[4] = {0};
    if (fbst == GL_FRAMEBUFFER_COMPLETE) {
        glReadPixels(100, 100, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, sample);
        printf("Readback pixel (expected R=0x33 G=0x66 B=0x99 A=0xFF): R=0x%02x G=0x%02x B=0x%02x A=0x%02x\n",
               sample[0], sample[1], sample[2], sample[3]);
    } else {
        printf("FBO status=0x%x (texture still sampleable via shader)\n", fbst);
    }

    // Mutate pixel in CPU mmap without re-uploading and verify GPU sees it immediately!
    px[100 * W + 100] = 0xFFAABBCCu;
    glFinish();
    if (fbst == GL_FRAMEBUFFER_COMPLETE) {
        glReadPixels(100, 100, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, sample);
        printf("After zero-copy CPU write (expected R=0xAA G=0xBB B=0xCC A=0xFF): R=0x%02x G=0x%02x B=0x%02x A=0x%02x\n",
               sample[0], sample[1], sample[2], sample[3]);
    }

    destroyImage(dpy, img);
    close(dmabuf_fd);
    close(ufd);
    munmap(px, SIZE);
    close(mfd);
    return 0;
}
