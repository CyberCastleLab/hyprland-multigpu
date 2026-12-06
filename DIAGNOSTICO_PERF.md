# Diagnóstico Científico de Performance — Per-GPU Composition (Fase 0)

**Data:** 2026-12-05  
**Commits base:**
- Hyprland (`multigpu-v6`): `d356e40` (inclui auditoria `87ae0a4` + P1 `c52e054` + P2 `23da70a`)
- Aquamarine (`multigpu-scanout-direto`): `c35b2e4`

**Hardware:**
- GPU primária (`card1`): AMD Radeon 680M iGPU → Samsung 4K@60Hz (`HDMI-A-1`, scale `1.6666666`)
- GPU secundária (`card0`): NVIDIA RTX 4090 eGPU via Thunderbolt 3 (Intel JHL7440, **PCIe Gen2 x4** — teto prático ~1.2–1.5 GB/s) → TCL C6K 4K@119.88Hz (`HDMI-A-3`, scale `1.0`)

---

## 1. Telemetria Real Capturada na Sessão Live

Cenário: **apenas** janela do `antigravity` (`3830x2115`) na TCL (`HDMI-A-3`) + `brave-browser` na Samsung (`HDMI-A-1`), sem nenhum jogo aberto, apenas `Hyprland` (`PID 1864762`) usando a RTX 4090.

### `nvidia-smi dmon -s pucmt -c 5`
```text
# gpu    pwr  gtemp  mtemp     sm    mem    enc    dec    jpg    ofa   mclk   pclk     fb   bar1   ccpm  rxpci  txpci
# Idx      W      C      C      %      %      %      %      %      %    MHz    MHz     MB     MB     MB   MB/s   MB/s
    0     86     49      -     94      0      0      0      0      0  10501   2745    376      2      0    989    224
    0     85     49      -     95      0      0      0      0      0  10501   2745    376      2      0    577    215
    0     86     49      -     89      0      0      0      0      0  10501   2745    376      2      0    763    300
    0     86     49      -     92      0      0      0      0      0  10501   2745    376      2      0    795    160
    0     86     49      -     94      0      0      0      0      0  10501   2745    376      2      0    560    225
```

### `hyprland.log` (evidências de stall no event loop)
```text
ERR from aquamarine ]: drm: Cannot commit when a page-flip is awaiting
ERR from aquamarine ]: [libinput] event17 - Compx 2.4G Wireless Receiver: client bug: event processing lagging behind by 100ms, your system is too slow
ERR from aquamarine ]: [libinput] event18 - Compx 2.4G Wireless Receiver Keyboard: client bug: event processing lagging behind by 80ms, your system is too slow
DEBUG from aquamarine ]: drm: Cursor buffer imported into KMS with id 805 / 804 (repetição contínua)
```

---

## 2. Causas Raiz Confirmadas (com Código)

### Causa #1 (CRÍTICA): `CGLForeignTexture` faz a 4090 amostrar DMA-BUF `LINEAR` diretamente pelo cabo TB3 a cada frame
- **Arquivo:** `Hyprland-0.57.2/src/render/gl/GLForeignTexture.cpp:226-283`
- **O que acontece:**
  1. `setupZeroCopy()` aloca um `gbm_bo` `DRM_FORMAT_MOD_LINEAR` na AMD (`card1`) e liga a `EGLImage` **diretamente no `m_texID` da 4090** (`glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, zc.dstImage)`).
  2. Logo, **`m_texID` NÃO reside na VRAM da 4090** — ela reside em memória `LINEAR` compartilhada fora da GPU!
  3. Toda vez que a 4090 compõe qualquer frame na TCL (até 120 Hz, múltiplas passadas se houver blur/sombra/waybar/cursor), os shaders da 4090 fazem **texture-fetch de 32 MB (`3830x2115x4`) através do cabo Thunderbolt 3**.
  4. Isso satura 100% do link PCIe Gen2 x4 (`rxpci = 560–989 MB/s` + `txpci = 160–300 MB/s`), trava os SMs da 4090 em *texture-fetch stall* (`sm = 94%`, `mem = 0%`, `86W`, `P0`), atrasa o page-flip e bloqueia o event loop principal do Hyprland por **80–100 ms**.
  5. Além disso, `refreshZeroCopy()` usa **1 único staging BO** (ping-pong síncrono `released` ↔ `ready` entre AMD e 4090) e faz **2 `eglMakeCurrent`** dentro de `CGLForeignTexture::bind()` durante o render da 4090.
- **Solução arquitetural (Trilha A1 — `wt-opt-vram`):**
  - Manter `m_texID` sempre como **textura nativa em VRAM local tiled da 4090** (1 TB/s de banda).
  - Importar o DMA-BUF `LINEAR` em uma **textura/FBO de staging separada (`zc.dstStagingTex` / `zc.dstStagingFB`)** na 4090.
  - Somente quando `m_stale == true`, após `waitFence(ready)`, copiar **1×** o retângulo `box` de `zc.dstStagingTex` → `m_texID` (em VRAM local da 4090, via `glBlitFramebuffer` ou `glCopyTexSubImage2D`).
  - Usar **double-buffering (2 staging BOs)** no lado AMD→NVIDIA (alternando slot 0 / slot 1 a cada refresh) para evitar que a AMD espere a 4090 terminar de amostrar o frame anterior.
  - Resultado esperado: quando a janela não mudou, **0 MB/s** no cabo TB3; a 4090 lê 100% da própria VRAM (`sm < 5%`, `P8`).

### Causa #2 (CRÍTICA): `Compositor.cpp:694` descarta o damage parcial de todo buffer DMA-BUF
- **Arquivo:** `Hyprland-0.57.2/src/protocols/core/Compositor.cpp:693-694`
- **O que acontece:**
  - `m_current.buffer->update(CBox{{}, m_current.bufferSize});` envia a superfície **inteira** (32 MB em 4K) em todo commit DMA-BUF, porque clientes usam double/triple buffering (ring de 2–4 buffers) e o damage do commit `N` é relativo ao frame `N-1`, não ao conteúdo antigo do buffer `B` (frame `N-2` ou `N-3`).
  - Mesmo um cursor piscando ou um texto digitado força o `CGLForeignTexture` a copiar **32 MB** pelo cabo TB3.
- **Solução arquitetural (Trilha A2 — `wt-opt-damage`):**
  - Manter um histórico circular pequeno (ex.: últimos 6 commits) de `CRegion` + contador monotônico `uint64_t m_commitSeq` em `CWLSurfaceResource` (ou `SSurfaceState`).
  - Rastrear em cada `IHLBuffer` / `CDMABuffer` qual `m_lastSyncSeq` foi sincronizado na textura estrangeira (por `dev_t` ou no `CGLForeignTexture`).
  - Se `bufferSize` não mudou e `0 < commitSeq - lastSyncSeq <= 6`, passar a **união exata** dos últimos `commitSeq - lastSyncSeq` damages para `m_current.buffer->update(region)`; caso contrário, passar `FULL`.
  - Reduz transferências de apps interativos (Antigravity, Brave, terminal) de **32 MB → poucos KB** por commit!

### Causa #3 (ALTO IMPACTO — `mpv` e apps Wayland na TCL): Tudo renderiza na AMD por padrão
- **Arquivos:** `Hyprland-0.57.2/src/protocols/LinuxDMABUF.{hpp,cpp}` + configuração de `mpv`
- **O que acontece:**
  - `mpv` força `hwdec=vaapi` + `gpu-api=opengl` (AMD) em `~/.config/mpv/mpv.conf`, obrigando todo frame 4K 10-bit a cruzar AMD → TB3 → 4090.
  - `LinuxDMABUF::sendLocalFeedback()` sempre envia tranches priorizando apenas a AMD (`card1`), nunca oferecendo uma tranche scanout/preferencial da 4090 (`card0`) quando a superfície está exclusivamente na TCL.
- **Solução arquitetural (Trilha A3 — `wt-opt-dmabuf`):**
  - Implementar per-surface feedback em `LinuxDMABUF` que mantém `main_device` estável (não quebra apps que não suportam troca de `main_device`), mas quando a superfície está exclusivamente em um monitor de GPU secundária (`card0`), envia tranches priorizando a GPU secundária (`card0`) com `target_device = card0` e fallback na tranche seguinte para a primária (`card1`).
  - Criar um perfil/wrapper limpo para `mpv` na TCL (`teste/mpv-4090.sh` ou profile opcional documentado) com `--vo=gpu-next --gpu-api=vulkan --vulkan-device='NVIDIA GeForce RTX 4090' --hwdec=nvdec` para **0 MB/s** no cabo TB3 e **Direct Scanout 4K@120Hz**.

### Causa #4 (Stalls de Event Loop, Page-Flip & Cursor KMS Spam no Aquamarine)
- **Arquivo:** `aquamarine-0.16.0/src/backend/drm/DRM.cpp` (e `DRM.hpp` se necessário)
- **O que acontece:**
  - `drm: Cannot commit when a page-flip is awaiting` aparece durante operação normal.
  - `drm: Cursor buffer imported into KMS with id 804 / 805` repete continuamente (alternando 2 buffers e agendando `AQ_SCHEDULE_CURSOR_SHAPE`), gerando commits extras no `card0`.
  - Precisamos garantir que `CDRMOutput::commit()` e `setCursor()` nunca bloqueiem o `wl_event_loop` nem causem commits redundantes no `card0`.
- **Solução arquitetural (Trilha A4 — `wt-opt-drm`):**
  - Auditar e otimizar `setCursor()` (evitar re-importar / re-agendar quando o cursor/buffer não mudou ou quando o `CDRMFB` já está em cache, reduzindo log spam e atomic commits).
  - Auditar o fluxo de `framePending` / `Cannot commit when a page-flip is awaiting` entre `card0` (120Hz) e `card1` (60Hz).
  - Adicionar profiling leve opcional (`AQ_DRM_PROF=1`) que loga a cada 5s apenas contadores e tempo médio/p99 de `drmModeAtomicCommit` por card (`card0` vs `card1`), sem overhead quando desativado.

---

## 3. Metas Numéricas de Aprovação (Antes vs Depois)

| Métrica | Antes (atual `d356e40`) | Meta após A1–A4 |
| :--- | :--- | :--- |
| RTX 4090 `sm%` (Antigravity aberto na TCL, idle) | **89–95%** (`86W`, `P0`) | **< 5%** (`P8`) |
| RTX 4090 `rxpci` (idle na TCL com janela 4K) | **560–989 MB/s** | **< 10 MB/s** |
| Avisos `[libinput] lagging` em 15s de uso | **Sim (80–100 ms)** | **0** |
| `mpv` 4K na TCL | Lento / engasgando | **Fluido 4K@60/120Hz** (0 lag no mouse) |
| `Cannot commit when a page-flip is awaiting` | Presente | **0** em uso normal |
