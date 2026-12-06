# Arquitetura Multi-GPU — Hyprland 0.57.2 + Aquamarine 0.16.0

Documentação técnica viva do fluxo de informação, composição por GPU, codecs de vídeo e diagnóstico de gargalos neste setup (**AMD Radeon 680M iGPU + NVIDIA RTX 4090 eGPU via Thunderbolt 3**).

---

## 1. Topologia de Hardware e o Gargalo Físico

```mermaid
flowchart LR
    subgraph MiniPC["Mini-PC (Host)"]
        CPU["CPU + RAM do Sistema"]
        AMD["AMD Radeon 680M (iGPU)\n/dev/dri/card1 | renderD128\nGPU Primária do Hyprland"]
        CPU <-->|"Alta banda (RAM compartilhada)"| AMD
    end

    subgraph TB3["Gargalo Físico"]
        BUS["Thunderbolt 3 (Intel JHL7440)\nPCIe Gen2 x4 (~1.5 GB/s real)\nAlta latência p/ leitura uncached"]
    end

    subgraph eGPU["eGPU Externa"]
        NV["NVIDIA RTX 4090 (24 GB VRAM)\n/dev/dri/card0 | renderD129 | /dev/nvidia0\nGPU Secundária (Composição Nativa)"]
    end

    AMD -->|"HDMI-A-1\n3840x2160 @ 60 Hz\nscale 1.6666666"| TV1["TV Samsung (4K60)"]
    NV -->|"HDMI-A-3\n3840x2160 @ 119.88 Hz\nscale 1.0"| TV2["TV TCL C6K (4K120)"]
    MiniPC <-->|"Qualquer pixel que cruze GPU\npaga pedágio aqui!"| TB3
    TB3 <--> eGPU
```

**Regra de Ouro da Arquitetura:**
Um frame 4K RGBA8 tem **33,2 MB**. A 120 Hz isso dá **~4 GB/s** — mais do que o dobro da capacidade inteira do link Thunderbolt 3 (~1,5 GB/s). Portanto, **toda janela precisa nascer, decodificar vídeo, renderizar e ser composta na mesma GPU do monitor onde ela aparece**.

---

## 2. Grafo Completo do Fluxo de Informação (Camada por Camada)

```mermaid
flowchart TD
    subgraph L1["Camada 1: Aplicações & Codecs"]
        APP_NV["Apps na 4090\nmpv (NVDEC + OpenGL)\nAntigravity (Chromium 10_nvidia.json)\nApps via run-on-focused-gpu na TCL"]
        APP_AMD["Apps na AMD\nBrave (VA-API + renderD128)\nmpv na Samsung (VA-API)\nXwayland / Portal"]
        APP_SHM["Apps SHM (CPU)\nNemo, wofi, cursores de tema"]
    end

    subgraph L2["Camada 2: Protocolos Wayland (Hyprland)"]
        DMABUF["LinuxDMABUF.cpp\n• preferredSecondaryDeviceFor(client)\n• Apps 4090 -> main_device = card0 + BLOCK_LINEAR_2D\n• Apps AMD -> main_device = card1\n• Modo IA -> todos voltam p/ card1"]
        SHM["SurfaceState.cpp (updateSHM)\n• Sobe direto p/ 4090 se janela só está na TCL\n• Sobe p/ AMD se está na Samsung"]
        SYNC["DRMSyncobj / dma_fence\nSincronização explícita sem bloqueio de CPU"]
    end

    subgraph L3["Camada 3: Buffers & Texturas (Hyprland)"]
        BUF_NV["CDMABuffer (foreignOwner = card0)\n• textureFor(4090) -> GL_TEXTURE_2D local (VRAM 4090)\n• m_texture (AMD) -> CGLForeignTexture LAZY (0 MB se ficar na TCL!)"]
        BUF_AMD["CDMABuffer (foreignOwner = nullptr)\n• m_texture -> GL_TEXTURE_2D local (AMD)\n• textureFor(4090) -> CGLForeignTexture zero-copy\n  (staging pool LINEAR + EXTERNAL_OES)"]
    end

    subgraph L4["Camada 4: Compositor & Renderer (Hyprland)"]
        GL_NV["Contexto EGL RTX 4090\n• Renderiza HDMI-A-3 a 119.88 Hz (~0.8 ms/frame)\n• Direct Scanout (tela cheia 4090 -> 0 ms)\n• Cursor HW no dumb allocator da própria 4090"]
        GL_AMD["Contexto EGL AMD 680M\n• Renderiza HDMI-A-1 a 60 Hz (~0.2 ms/frame)\n• Se receber janela da 4090 -> PBO readback (~20 ms!)"]
        OCC["OutputCommitCoordinator + MonitorFrameScheduler\nCoordena page-flip, damage ring e fences"]
    end

    subgraph L5["Camada 5: Aquamarine (DRM / KMS)"]
        AQ_NV["CDRMBackend card0 (4090)\n• setNativeComposition(true)\n• CDRMFB (verifica backend)\n• setCursor em RAM -> write sequencial\n• HDR TEST_ONLY sem modeset"]
        AQ_AMD["CDRMBackend card1 (AMD)\n• Scanout nativo HDMI-A-1"]
    end

    APP_NV --> DMABUF --> BUF_NV --> GL_NV --> OCC --> AQ_NV
    APP_AMD --> DMABUF --> BUF_AMD --> GL_AMD --> OCC --> AQ_AMD
    BUF_AMD -. "Se janela AMD estiver na TCL\n(ex: Brave na TCL)" .-> GL_NV
    BUF_NV -. "ALERTA: se janela 4090 for p/ Samsung\n(PBO readback 20-32 ms!)" .-> GL_AMD
    APP_SHM --> SHM --> GL_NV
    APP_SHM --> SHM --> GL_AMD
    SYNC --> OCC
```

---

## 3. Os 4 Caminhos Possíveis de uma Janela (e o Custo de Cada Um)

| Caminho | Exemplo real | GPU do App | GPU do Monitor | Tráfego TB3 | Custo / Frame | Status |
| :--- | :--- | :---: | :---: | :---: | :---: | :--- |
| **1. Nativo 4090** | `mpv` / `Antigravity` na **TCL (`HDMI-A-3`)** | RTX 4090 | RTX 4090 | **~0–18 MB/s** | **~0,8 ms** (120 FPS) | Ótimo (`BLOCK_LINEAR_2D` na VRAM) |
| **2. Nativo AMD** | `Brave` / `mpv` na **Samsung (`HDMI-A-1`)** | AMD 680M | AMD 680M | **0 MB/s** | **~0,2 ms** (60 FPS) | Ótimo (RAM compartilhada) |
| **3. Cruzado AMD → 4090** | `Brave` arrastado para a **TCL (`HDMI-A-3`)** | AMD 680M | RTX 4090 | Proporcional ao damage | **~1–5 ms** | Bom (staging pool zero-copy `EXTERNAL_OES`, 0 CPU) |
| **4. Cruzado 4090 → AMD** | `mpv` (4090) ou `Antigravity` na **Samsung (`HDMI-A-1`)** | RTX 4090 | AMD 680M | **150–465 MB/s TX** | **20–32 ms** (`FT CPU readPixels`) | **GARGALO GRAVE** — trava o loop principal inteiro! |

> [!WARNING]
> O caminho **#4 (4090 → AMD)** foi exatamente o que disparou os stalls `aqFD(39:/dev/dri/card1)` de **16–32 ms** no `/tmp/hypr-stalls.log`! Como o driver NVIDIA não permite renderizar FBO em buffer `LINEAR` compartilhado, toda vez que uma janela da 4090 precisa ser desenhada na Samsung (`HDMI-A-1`), o Hyprland é obrigado a fazer `glReadPixels` (PBO) da 4090 pela Thunderbolt 3 para a CPU e subir na AMD (~20 ms síncronos, travando os dois monitores).

---

## 4. Pipeline de Vídeo e Codecs (`mpv` e `Brave`)

### 4.1 Como o `mpv` decodifica e exibe hoje

```mermaid
flowchart LR
    FILE["Arquivo 4K60\n(H.264 / HEVC / VP9 / AV1)"] --> WRAP["~/.local/bin/mpv\nCheca monitor focado"]
    WRAP -->|"TCL (HDMI-A-3) focada\n(e ativa)"| NV_DEC["NVDEC (hardware 4090)\ncuda[nv12] na VRAM da 4090"]
    NV_DEC -->|"CUDA -> OpenGL interop\n(dentro da VRAM da 4090)"| NV_VO["mpv --vo=gpu --gpu-api=opengl\nBLOCK_LINEAR_2D (VRAM 4090)"]
    NV_VO -->|"Zero-copy VRAM -> VRAM\nou Direct Scanout"| TCL["TCL 4K@119.88Hz"]

    WRAP -->|"Samsung (HDMI-A-1) focada\nou Modo IA"| AMD_DEC["VA-API (hardware AMD 680M)\nradeonsi H264/HEVC/VP9/AV1"]
    AMD_DEC --> AMD_VO["mpv vo=gpu-next (mpv.conf)\nOpenGL na AMD 680M"]
    AMD_VO --> SAM["Samsung 4K@60Hz"]
```

**Por que o `mpv` ainda pode parecer lento em certos casos (causas concretas):**
1. **Abrir o `mpv` com o foco na Samsung e depois jogar na TCL (ou vice-versa):** o wrapper `~/.local/bin/mpv` escolhe a GPU no momento do lançamento. Se ele nasce na 4090 e aparece na Samsung (ou sobrepõe 1 px da Samsung), cai no **Caminho #4** (`20–32 ms/frame`, `FT CPU readPixels`, ~15 frames dropados/s).
2. **`mpv.conf` global conflitando parcialmente com o wrapper:** `~/.config/mpv/mpv.conf` tem `vo=gpu-next`, `hwdec=vaapi`, `profile=fast`, `loop-file=inf`. O wrapper sobrescreve `--vo=gpu --gpu-api=opengl --hwdec=nvdec --video-sync=display-resample`, mas `--vo=gpu` + `rgba16f` + `display-resample` sem `--interpolation` em 60fps→120Hz ou 24fps→120Hz pode gerar judder se o Direct Scanout não engatar ou se o `wp_presentation` não estiver preciso.
3. **Brave travado na AMD (`~/.config/brave-flags.conf`):** o Brave tem `--render-node-override=/dev/dri/by-path/pci-0000:35:00.0-render` + `VaapiVideoDecodeLinuxGL`. Na Samsung ele é 100% nativo na AMD; na TCL ele usa o **Caminho #3** (AMD → staging pool → 4090), então vídeo 4K no YouTube dentro do Brave na TCL atravessa a Thunderbolt 3.

---

## 5. Modo IA (Preservação de 0 MiB na RTX 4090)

Quando o cabo HDMI secundário (TCL → Mini-PC) for conectado e `HDMI-A-3` for desabilitada:
1. O Aquamarine detecta que `card0` não tem nenhum output habilitado.
2. O Hyprland chama `releaseUnusedDevices()` e destrói o contexto EGL da 4090 (`0 MiB` VRAM).
3. `LinuxDMABUF::preferredSecondaryDeviceFor()` vê `m_samplingTranches` vazio e volta todos os clientes para `main_device = AMD`.
4. Os wrappers (`~/.local/bin/run-on-focused-gpu`, `~/.local/bin/mpv`, `~/.local/bin/antigravity`) verificam `.name == "HDMI-A-3" and .focused == true and (.disabled | not)` — quando `HDMI-A-3` está desabilitada, nenhum wrapper encosta na 4090.

---

## 6. Como Diagnosticar Qualquer Gargalo em 10 Segundos

| Ferramenta | Comando / Arquivo | O que revela |
| :--- | :--- | :--- |
| **Stalls > 15 ms (sempre ativo)** | `tail -n 30 /tmp/hypr-stalls.log` | Mostra o **FD exato** (`aqFD(39:/dev/dri/card1)` vs `card0`) e a função exata (`GLRenderer:passRender`, `SurfaceState:updateSHM`, `Pointer:*`, `OCC:*`) que travou o loop principal. |
| **Profiler ao vivo (sem reiniciar)** | `touch /tmp/hypr-pergpu-prof.enable` → usar 5s → `rm /tmp/hypr-pergpu-prof.enable && cat /tmp/hypr-pergpu-prof.log` | FPS real por monitor, tempo médio/máximo de frame, trocas `makeDeviceCurrent/s`, e se houve `FT zero-copy` ou `FT CPU readPixels` (Caminho #4!). |
| **Banda PCIe / NVDEC da 4090** | `nvidia-smi dmon -s put -d 1 -c 5` | `dec %` (NVDEC ativo?), `rxpci`/`txpci` (tráfego na TB3), `sm %`, `mem %`, `pwr W`. |
| **Script unificado** | `teste/perfilar-hyprland.sh 10` | Junta `dmon` + `PerGpuProf` + `stalls` + mapa de GPUs dos processos em um único relatório. |

---

## 7. Mapa de Arquivos Modificados no Projeto

- **Hyprland (`Hyprland-0.57.2`, branch `multigpu-v6`, patch em `patches/hyprland-0.57.2-multigpu-v6.patch`):**
  - `src/protocols/LinuxDMABUF.{hpp,cpp}` — feedback por cliente (`main_device = card0` para apps 4090), classificação `foreignOwnerFor`, promoção dinâmica.
  - `src/protocols/types/DMABuffer.{hpp,cpp}` & `SurfaceState.cpp` — fast-path NVIDIA, textura lazy na AMD, upload SHM direto para 4090.
  - `src/render/OpenGL.{hpp,cpp}`, `GLTexture.{hpp,cpp}`, `GLForeignTexture.{hpp,cpp}` — contextos EGL por GPU, `m_unflushedWork` por dispositivo, staging pool zero-copy `EXTERNAL_OES`, storage lazy em `CGLForeignTexture`, pre-warm de shaders.
  - `src/pointer/PointerManager.{hpp,cpp}` — cursor HW no dumb allocator da própria 4090.
  - `src/output/Monitor.{hpp,cpp}`, `MonitorFrameScheduler.cpp` — Direct Scanout seguro por GPU e fences corretos.
  - `src/layout/supplementary/DragController.cpp`, `WindowTarget.cpp`, `InputManager.cpp` — redução de spam 1000 Hz no arrasto/resize e blur pré-calculado durante drag.
  - `src/protocols/ImageCopyCapture.cpp`, `CursorshareSession.cpp`, `SinglePixel.cpp` — captura de tela na GPU correta.
  - `src/render/PerGpuProf.hpp` — profiler microsegundo e detector de stalls.
- **Aquamarine (`aquamarine-0.16.0`, branch `multigpu-scanout-direto`, patch em `patches/aquamarine-0.16.0-multigpu-scanout-direto.patch`):**
  - `src/backend/drm/DRM.cpp` — `setNativeComposition`, `setCursor` em RAM + write sequencial + dedup, HDR `TEST_ONLY` sem modeset, validação de backend em `CDRMFB::create()`.
- **Wrappers de usuário (sem tocar em `/usr` ou `/etc`):**
  - `~/.local/bin/run-on-focused-gpu`, `~/.local/bin/mpv`, `~/.local/bin/antigravity`
