// Sonda: uma placa consegue usar uma imagem alocada na outra?
//
// Para cada caso, aloca uma imagem 4K XRGB8888 numa placa (GBM), exporta como dma-buf e testa
// os três usos que importam para o envio direto numa tela da placa secundária:
//   [hypr]  drmPrimeFDToHandle no render node da placa principal (o que o Hyprland faz em
//           CLinuxDMABUFParamsResource::commence() com TODO buffer de cliente)
//   [tex]   eglCreateImage na placa principal (o que o Hyprland faz para virar textura)
//   [kms]   drmPrimeFDToHandle + drmModeAddFB2WithModifiers no nó KMS da placa da tela
//           (o que o Aquamarine faz em CDRMFB::import() para mostrar a imagem)
//
// Não muda nada no sistema: só aloca, testa e libera.
// Uso: sonda_dmabuf <render-da-4090> <card-da-4090> <render-da-amd> <card-da-amd>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <drm_fourcc.h>
#include <fcntl.h>
#include <gbm.h>
#include <unistd.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

static std::string exporterOf(int fd) {
    std::ifstream f("/proc/self/fdinfo/" + std::to_string(fd));
    std::string   line;
    while (std::getline(f, line))
        if (line.rfind("exp_name:", 0) == 0)
            return line.substr(9);
    return " ?";
}

struct SEgl {
    EGLDisplay                                   dpy = EGL_NO_DISPLAY;
    PFNEGLCREATEIMAGEKHRPROC                     createImage  = nullptr;
    PFNEGLDESTROYIMAGEKHRPROC                    destroyImage = nullptr;
};

static SEgl eglFor(gbm_device* gbm) {
    SEgl e;
    auto getPlatformDisplay = (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    e.dpy                   = getPlatformDisplay(EGL_PLATFORM_GBM_KHR, gbm, nullptr);
    if (e.dpy == EGL_NO_DISPLAY || !eglInitialize(e.dpy, nullptr, nullptr)) {
        e.dpy = EGL_NO_DISPLAY;
        return e;
    }
    e.createImage  = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    e.destroyImage = (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
    return e;
}

static const char* yn(bool b) {
    return b ? "SIM" : "não";
}

static bool primeImport(int devFd, int dmabufFd, uint32_t* handleOut) {
    uint32_t h = 0;
    if (drmPrimeFDToHandle(devFd, dmabufFd, &h) != 0)
        return false;
    if (handleOut)
        *handleOut = h;
    else
        drmCloseBufferHandle(devFd, h);
    return true;
}

static bool eglImport(const SEgl& e, gbm_bo* bo, int fd) {
    if (e.dpy == EGL_NO_DISPLAY)
        return false;
    const uint64_t   mod = gbm_bo_get_modifier(bo);
    std::vector<EGLint> a = {
        EGL_WIDTH,
        (EGLint)gbm_bo_get_width(bo),
        EGL_HEIGHT,
        (EGLint)gbm_bo_get_height(bo),
        EGL_LINUX_DRM_FOURCC_EXT,
        (EGLint)gbm_bo_get_format(bo),
        EGL_DMA_BUF_PLANE0_FD_EXT,
        fd,
        EGL_DMA_BUF_PLANE0_OFFSET_EXT,
        (EGLint)gbm_bo_get_offset(bo, 0),
        EGL_DMA_BUF_PLANE0_PITCH_EXT,
        (EGLint)gbm_bo_get_stride_for_plane(bo, 0),
    };
    if (mod != DRM_FORMAT_MOD_INVALID) {
        a.insert(a.end(), {EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, (EGLint)(mod & 0xFFFFFFFF), EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, (EGLint)(mod >> 32)});
    }
    a.push_back(EGL_NONE);
    EGLImageKHR img = e.createImage(e.dpy, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, a.data());
    if (img == EGL_NO_IMAGE_KHR)
        return false;
    e.destroyImage(e.dpy, img);
    return true;
}

static bool kmsImport(int cardFd, gbm_bo* bo, int fd) {
    uint32_t handle = 0;
    if (!primeImport(cardFd, fd, &handle))
        return false;
    const uint64_t mod        = gbm_bo_get_modifier(bo);
    uint32_t       handles[4] = {handle, 0, 0, 0};
    uint32_t       pitches[4] = {gbm_bo_get_stride_for_plane(bo, 0), 0, 0, 0};
    uint32_t       offsets[4] = {gbm_bo_get_offset(bo, 0), 0, 0, 0};
    uint64_t       mods[4]    = {mod, 0, 0, 0};
    uint32_t       fbId       = 0;
    int            r          = drmModeAddFB2WithModifiers(cardFd, gbm_bo_get_width(bo), gbm_bo_get_height(bo), gbm_bo_get_format(bo), handles, pitches, offsets,
                                                           mod == DRM_FORMAT_MOD_INVALID ? nullptr : mods, &fbId, mod == DRM_FORMAT_MOD_INVALID ? 0 : DRM_MODE_FB_MODIFIERS);
    if (r == 0)
        drmModeRmFB(cardFd, fbId);
    drmCloseBufferHandle(cardFd, handle);
    return r == 0;
}

static void testCase(const char* label, gbm_device* allocOn, uint64_t forcedMod, const SEgl& primaryEgl, int primaryRender, int displayCard) {
    gbm_bo* bo = nullptr;
    if (forcedMod == DRM_FORMAT_MOD_INVALID)
        bo = gbm_bo_create(allocOn, 3840, 2160, GBM_FORMAT_XRGB8888, GBM_BO_USE_SCANOUT | GBM_BO_USE_RENDERING);
    else
        bo = gbm_bo_create_with_modifiers2(allocOn, 3840, 2160, GBM_FORMAT_XRGB8888, &forcedMod, 1, GBM_BO_USE_SCANOUT | GBM_BO_USE_RENDERING);
    if (!bo) {
        printf("%-46s alocação FALHOU\n", label);
        return;
    }
    const int fd = gbm_bo_get_fd(bo);
    printf("%-46s mod=0x%016llx exportado por:%s\n", label, (unsigned long long)gbm_bo_get_modifier(bo), exporterOf(fd).c_str());
    printf("    [hypr] principal aceita o dma-buf ........ %s\n", yn(primeImport(primaryRender, fd, nullptr)));
    printf("    [tex]  principal cria textura ............ %s\n", yn(eglImport(primaryEgl, bo, fd)));
    printf("    [kms]  placa da tela mostra direto ...... %s\n", yn(kmsImport(displayCard, bo, fd)));
    close(fd);
    gbm_bo_destroy(bo);
}

int main(int argc, char** argv) {
    if (argc != 5) {
        fprintf(stderr, "uso: %s <render-4090> <card-4090> <render-amd> <card-amd>\n", argv[0]);
        return 2;
    }
    const int nvRender = open(argv[1], O_RDWR | O_CLOEXEC), nvCard = open(argv[2], O_RDWR | O_CLOEXEC);
    const int amdRender = open(argv[3], O_RDWR | O_CLOEXEC), amdCard = open(argv[4], O_RDWR | O_CLOEXEC);
    if (nvRender < 0 || nvCard < 0 || amdRender < 0 || amdCard < 0) {
        perror("open");
        return 1;
    }
    gbm_device* gNv  = gbm_create_device(nvRender);
    gbm_device* gAmd = gbm_create_device(amdRender);
    if (!gNv || !gAmd) {
        fprintf(stderr, "gbm_create_device falhou\n");
        return 1;
    }
    printf("GBM 4090: %s | GBM AMD: %s\n\n", gbm_device_get_backend_name(gNv), gbm_device_get_backend_name(gAmd));
    const SEgl amdEgl = eglFor(gAmd);
    printf("EGL na AMD: %s\n\n", amdEgl.dpy == EGL_NO_DISPLAY ? "FALHOU" : eglQueryString(amdEgl.dpy, EGL_VENDOR));

    puts("== Imagem de um jogo na 4090, para a TV na 4090 (principal = AMD, como hoje) ==");
    testCase("4090, modificador escolhido pelo driver", gNv, DRM_FORMAT_MOD_INVALID, amdEgl, amdRender, nvCard);
    testCase("4090, block-linear (0x300000000606014)", gNv, 0x300000000606014ULL, amdEgl, amdRender, nvCard);
    testCase("4090, LINEAR", gNv, DRM_FORMAT_MOD_LINEAR, amdEgl, amdRender, nvCard);

    puts("\n== Imagem montada na AMD (como o desktop hoje), para a TV na 4090 ==");
    testCase("AMD, LINEAR (o que o Aquamarine usa entre placas)", gAmd, DRM_FORMAT_MOD_LINEAR, amdEgl, amdRender, nvCard);

    gbm_device_destroy(gNv);
    gbm_device_destroy(gAmd);
    return 0;
}
