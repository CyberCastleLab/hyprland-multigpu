// Sonda Nível 2b: testa se a RTX 4090 (Vulkan NVIDIA) consegue importar um dma-buf LINEAR
// alocado na iGPU AMD (GBM renderD128) via VK_EXT_external_memory_dma_buf.
#define _GNU_SOURCE
#include <drm_fourcc.h>
#include <fcntl.h>
#include <gbm.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <vulkan/vulkan.h>

int main(void) {
    int amd_fd = open("/dev/dri/by-path/pci-0000:35:00.0-render", O_RDWR | O_CLOEXEC);
    if (amd_fd < 0) amd_fd = open("/dev/dri/renderD128", O_RDWR | O_CLOEXEC);
    if (amd_fd < 0) { perror("open AMD render node"); return 1; }

    struct gbm_device* gbm = gbm_create_device(amd_fd);
    if (!gbm) { fprintf(stderr, "gbm_create_device failed\n"); return 1; }

    uint64_t linear = DRM_FORMAT_MOD_LINEAR;
    struct gbm_bo* bo = gbm_bo_create_with_modifiers2(gbm, 1920, 1080, GBM_FORMAT_ABGR8888, &linear, 1, GBM_BO_USE_RENDERING);
    if (!bo) bo = gbm_bo_create(gbm, 1920, 1080, GBM_FORMAT_ABGR8888, GBM_BO_USE_LINEAR | GBM_BO_USE_RENDERING);
    if (!bo) { fprintf(stderr, "gbm_bo_create LINEAR failed\n"); return 1; }

    int dmabuf_fd = gbm_bo_get_fd(bo);
    uint32_t stride = gbm_bo_get_stride(bo);
    printf("AMD GBM LINEAR BO: 1920x1080 stride=%u fd=%d\n", stride, dmabuf_fd);

    VkApplicationInfo app = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "sonda_vk_dmabuf",
        .apiVersion = VK_API_VERSION_1_2,
    };
    VkInstanceCreateInfo ici = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app,
    };
    VkInstance inst = VK_NULL_HANDLE;
    if (vkCreateInstance(&ici, NULL, &inst) != VK_SUCCESS) {
        fprintf(stderr, "vkCreateInstance failed\n");
        return 1;
    }

    uint32_t count = 0;
    vkEnumeratePhysicalDevices(inst, &count, NULL);
    VkPhysicalDevice* devs = calloc(count, sizeof(VkPhysicalDevice));
    vkEnumeratePhysicalDevices(inst, &count, devs);

    VkPhysicalDevice nv = VK_NULL_HANDLE;
    for (uint32_t i = 0; i < count; ++i) {
        VkPhysicalDeviceProperties p;
        vkGetPhysicalDeviceProperties(devs[i], &p);
        printf("Vulkan device[%u]: %s (vendor=0x%x)\n", i, p.deviceName, p.vendorID);
        if (p.vendorID == 0x10de) nv = devs[i];
    }
    free(devs);
    if (!nv) { fprintf(stderr, "NVIDIA Vulkan device not found\n"); return 1; }

    uint32_t qcount = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(nv, &qcount, NULL);
    VkQueueFamilyProperties* qprops = calloc(qcount, sizeof(VkQueueFamilyProperties));
    vkGetPhysicalDeviceQueueFamilyProperties(nv, &qcount, qprops);
    uint32_t transferQ = UINT32_MAX;
    for (uint32_t i = 0; i < qcount; ++i) {
        if ((qprops[i].queueFlags & VK_QUEUE_TRANSFER_BIT) && !(qprops[i].queueFlags & VK_QUEUE_GRAPHICS_BIT)) {
            transferQ = i; break;
        }
    }
    if (transferQ == UINT32_MAX) transferQ = 0;
    printf("Selected NVIDIA queue family %u (flags=0x%x)\n", transferQ, qprops[transferQ].queueFlags);
    free(qprops);

    const char* exts[] = {
        VK_KHR_EXTERNAL_MEMORY_EXTENSION_NAME,
        VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME,
        VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME,
    };
    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = transferQ,
        .queueCount = 1,
        .pQueuePriorities = &prio,
    };
    VkDeviceCreateInfo dci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &qci,
        .enabledExtensionCount = 3,
        .ppEnabledExtensionNames = exts,
    };
    VkDevice dev = VK_NULL_HANDLE;
    VkResult res = vkCreateDevice(nv, &dci, NULL, &dev);
    if (res != VK_SUCCESS) {
        fprintf(stderr, "vkCreateDevice failed: %d\n", res);
        return 1;
    }

    PFN_vkGetMemoryFdPropertiesKHR pfnGetProps =
        (PFN_vkGetMemoryFdPropertiesKHR)vkGetDeviceProcAddr(dev, "vkGetMemoryFdPropertiesKHR");
    if (!pfnGetProps) { fprintf(stderr, "vkGetMemoryFdPropertiesKHR not found\n"); return 1; }

    VkMemoryFdPropertiesKHR fdProps = { .sType = VK_STRUCTURE_TYPE_MEMORY_FD_PROPERTIES_KHR };
    res = pfnGetProps(dev, VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT, dmabuf_fd, &fdProps);
    printf("vkGetMemoryFdPropertiesKHR(DMA_BUF): res=%d memoryTypeBits=0x%x\n", res, fdProps.memoryTypeBits);

    if (res == VK_SUCCESS && fdProps.memoryTypeBits != 0) {
        VkExternalMemoryBufferCreateInfo extBuf = {
            .sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_BUFFER_CREATE_INFO,
            .handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
        };
        VkBufferCreateInfo bci = {
            .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            .pNext = &extBuf,
            .size = (VkDeviceSize)stride * 1080,
            .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
            .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
        };
        VkBuffer buf = VK_NULL_HANDLE;
        res = vkCreateBuffer(dev, &bci, NULL, &buf);
        printf("vkCreateBuffer(DMA_BUF TRANSFER_DST): res=%d\n", res);
        if (res == VK_SUCCESS) {
            VkMemoryRequirements req;
            vkGetBufferMemoryRequirements(dev, buf, &req);
            uint32_t compat = req.memoryTypeBits & fdProps.memoryTypeBits;
            printf("Buffer req.memoryTypeBits=0x%x compat=0x%x req.size=%llu\n",
                   req.memoryTypeBits, compat, (unsigned long long)req.size);
            if (compat != 0) {
                uint32_t memIdx = (uint32_t)__builtin_ctz(compat);
                int dup_fd = fcntl(dmabuf_fd, F_DUPFD_CLOEXEC, 0);
                VkMemoryDedicatedAllocateInfo ded = {
                    .sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
                    .buffer = buf,
                };
                VkImportMemoryFdInfoKHR imp = {
                    .sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR,
                    .pNext = &ded,
                    .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
                    .fd = dup_fd,
                };
                VkMemoryAllocateInfo mai = {
                    .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                    .pNext = &imp,
                    .allocationSize = req.size,
                    .memoryTypeIndex = memIdx,
                };
                VkDeviceMemory mem = VK_NULL_HANDLE;
                res = vkAllocateMemory(dev, &mai, NULL, &mem);
                printf("vkAllocateMemory(import AMD dma-buf into NVIDIA): res=%d\n", res);
                if (res == VK_SUCCESS) {
                    res = vkBindBufferMemory(dev, buf, mem, 0);
                    printf("vkBindBufferMemory: res=%d => %s\n", res, res == VK_SUCCESS ? "SUCCESS! 4090->AMD VULKAN DMA WORKS!" : "FAILED");
                    vkFreeMemory(dev, mem, NULL);
                } else {
                    close(dup_fd);
                }
            }
            vkDestroyBuffer(dev, buf, NULL);
        }
    } else {
        printf("RESULT: NVIDIA Vulkan CANNOT import AMD LINEAR dma-buf (memoryTypeBits=0)\n");
    }

    vkDestroyDevice(dev, NULL);
    vkDestroyInstance(inst, NULL);
    close(dmabuf_fd);
    gbm_bo_destroy(bo);
    gbm_device_destroy(gbm);
    close(amd_fd);
    return 0;
}
