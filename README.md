# Hyprland Multi-GPU — Native Per-GPU Composition for 4K@120Hz eGPU + iGPU

[![Verify Patches & Scripts](https://github.com/CyberCastleLab/hyprland-multigpu/actions/workflows/verify-patches.yml/badge.svg)](https://github.com/CyberCastleLab/hyprland-multigpu/actions/workflows/verify-patches.yml)

> **Live Interactive Engineering Wiki:** https://cybercastlelab.github.io/hyprland-multigpu/wiki/

Patches, architecture documentation, measurement probes, and session tooling for running **Hyprland 0.57.2** and **Aquamarine 0.16.0** with **true per-GPU native composition** on hybrid iGPU + eGPU Linux setups (tested on **AMD Radeon 680M** + **NVIDIA RTX 4090 over Thunderbolt 3**).

- **Zero 4K copies over Thunderbolt** for native windowed and fullscreen workloads.
- **119.5 FPS composed** (windowed) and **119.88 FPS Direct Scanout** (fullscreen) on a 4K@120Hz display driven by the eGPU.
- **Half the end-to-end latency** (`15.9 ms → 8.2 ms`) via deadline-based `late_latch` v2, `wp_commit_timing` early-release, and hardware vblank phase-locking.
- **0 stalls ≥ 8 ms** across `native`, `cross-GPU`, and `SHM` regression workloads.
- **0 MiB VRAM on the eGPU in AI Mode** — EGL and Vulkan contexts on the secondary GPU are automatically torn down when no active output uses it.
- **Rolling-release resilient (`pacman -Syu` / `yay` safe):** automatic volatile shared-library bundling in `prefix/lib` + session wrapper with automatic rollback (`current → previous → /usr/bin/Hyprland`).

---

## Real Hardware Benchmarks

Reference machine: Minisforum UM690 (Ryzen 9 6900HX + Radeon 680M iGPU) + RTX 4090 eGPU (Thunderbolt 3, 20 Gb/s link, NVIDIA open kernel driver `620.85.02`), driving a 4K@60Hz Samsung TV on the iGPU (`HDMI-A-1`) and a 4K@120Hz TCL C6K TV on the eGPU (`HDMI-A-3`).

| Metric on 4K@120Hz eGPU Display (`HDMI-A-3`) | Stock / Baseline | Current (`76ad5a5` + `c271bcc`) |
|---|---:|---:|
| Fullscreen Vulkan app (Direct Scanout) | 9 FPS | **119.88 FPS** |
| Windowed NVIDIA OpenGL app (`es2gears_wayland`) | 61–86 FPS | **113–119.5 FPS** |
| Commit-to-presentation latency (frame callback) | 15.76 ms | **8.14 ms** |
| Presentation-paced 3 ms client (with another app animating) | 0% in 1 vblank | **77–82% in 1 vblank** |
| Main-thread stalls ≥ 8 ms (`native` / `cross` / `shm`) | 6 / 9 / 584 | **0 / 0 / 0** |
| Thunderbolt bandwidth in native workload | 574 MB/s (noise) | **3–6 MB/s** |
| eGPU VRAM usage when output disabled (AI Mode) | ~400+ MiB | **0 MiB** |

---

## Key Architectural Changes

1. **Aquamarine (`c271bcc`, 6 files, 71 KB):** native per-GPU swapchains (`setNativeComposition`), secondary-GPU Direct Scanout (`directScanoutFB`), hardware cursors via `dumbAllocator`, multi-backend `CDRMBufferAttachment`, partial damage blit, and non-blocking HDR/colorspace atomic commits.
2. **Per-GPU EGL & Cross-GPU Copy (`Hyprland`):** independent `CGLDeviceContext` per GPU with `WP<CGLDeviceContext>` lifetime safety on `CGLFramebuffer`/`CGLRenderbuffer`, direct cross-GPU `LINEAR` import via `GL_TEXTURE_EXTERNAL_OES`, 1 `CGLForeignTexture` per surface+GPU (`retarget()` + `tryPushZeroCopy()` on commit), async `GLVulkanCopy` (4090 → AMD) with 6-entry `VkImage` cache, and backpressured frame callbacks with 50 ms cap.
3. **120 Hz Frame Pacing:** `wp_commit_timing` early-release for timestamps due on the upcoming vblank (unblocking NVIDIA `egl-wayland2` and Mesa from ~85 FPS to 119.5 FPS), hardware vblank phase-grid locking (filtering +0.3–1.0 ms NVIDIA flip jitter), and deadline-based `late_latch` v2 with a 64-commit adaptive window and 30-second self-protection circuit breaker.
4. **SHM Optimization:** skips redundant primary-GPU uploads for secondary-only SHM surfaces while keeping `m_current.texture` non-null, plus 1 s `deviceLastSeen` tracking to avoid synchronous `copyTextureTo` fallbacks.

---

## Repository Layout

| Path | Description |
|---|---|
| [`wiki/index.html`](wiki/index.html) | **Interactive Engineering Wiki** (dark theme, zero external dependencies): clickable 6-layer system hierarchy, 8.33 ms vblank timeline SVG, 3 frame-path tabs, benchmarks, operational cookbook, and upstream breakdown |
| [`patches/aquamarine-0.16.0-multigpu-scanout-direto.patch`](patches/aquamarine-0.16.0-multigpu-scanout-direto.patch) | Clean 6-file patch against `aquamarine v0.16.0` |
| [`patches/hyprland-0.57.2-multigpu-v6.patch`](patches/hyprland-0.57.2-multigpu-v6.patch) | Full patch against `Hyprland v0.57.2` |
| [`teste/`](teste/) | `regressao-real.sh` (median of 3 runs on isolated empty workspaces), `medir-ritmo.sh` (1-vblank rhythm matrix), `promover-build.sh` (atomic promotion + volatile `.so` bundling), and `sessao-multigpu.sh` (automatic crash rollback) |
| [`experimentos/`](experimentos/) | C/C++ Wayland & DRM/Vulkan diagnostic probes (`sonda_pres`, `sonda_lat`, `sonda_dmabuf`, `sonda_vk_dmabuf`, `sonda_scissor`) |
| [`medicoes.txt`](medicoes.txt) | Per-commit regression log |

---

## Quick Build & Apply

```bash
# 1. Clone exact upstream tags
git clone --branch v0.16.0 https://github.com/hyprwm/aquamarine.git aquamarine-0.16.0
git clone --branch v0.57.2 https://github.com/hyprwm/Hyprland.git Hyprland-0.57.2

# 2. Apply patches
git -C aquamarine-0.16.0 apply ../patches/aquamarine-0.16.0-multigpu-scanout-direto.patch
git -C Hyprland-0.57.2 apply ../patches/hyprland-0.57.2-multigpu-v6.patch

# 3. Build & install Aquamarine into a local prefix (leaves /usr untouched)
P="$PWD/prefix"
cmake -S aquamarine-0.16.0 -B aquamarine-0.16.0/build -G Ninja -DCMAKE_INSTALL_PREFIX="$P"
cmake --build aquamarine-0.16.0/build -j8 && cmake --install aquamarine-0.16.0/build

# 4. Build Hyprland with RPATH pointing to prefix/lib
PKG_CONFIG_PATH="$P/lib/pkgconfig:$P/share/pkgconfig" \
cmake -S Hyprland-0.57.2 -B Hyprland-0.57.2/build -G Ninja \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_INSTALL_PREFIX="$P" \
  -DNO_HYPRPM=ON -DBUILD_TESTING=OFF \
  -DCMAKE_BUILD_RPATH="$P/lib" -DCMAKE_INSTALL_RPATH="$P/lib" \
  -DPython3_EXECUTABLE=/usr/bin/python3
cmake --build Hyprland-0.57.2/build -j12

# 5. Promote binary & freeze volatile shared libraries (rolling-release safe)
./teste/promover-build.sh
```

---

## Live Runtime A/B Toggles (No Session Restart)

Features can be toggled live (polled every 500 ms via `stat`):

```bash
echo "late_latch" > /tmp/hypr-pergpu-disable   # disable live
rm -f /tmp/hypr-pergpu-disable                 # re-enable all
```

Supported flags: `late_latch`, `backpressure`, `direct_linear`, `async_zc`, `vulkan_copy`, `feedback2a`, `async_pbo`, `priority_120hz`, `rtkit`.

## License

Patches follow the **BSD-3-Clause** license of upstream Hyprland and Aquamarine.
