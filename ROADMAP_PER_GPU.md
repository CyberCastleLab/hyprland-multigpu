# Roadmap: Composição Per-GPU no Hyprland + Aquamarine

Plano técnico para fazer **cada GPU compor diretamente os monitores ligados nela** (AMD iGPU compõe a Samsung; RTX 4090 compõe a TCL em 4K@120Hz), eliminando a cópia cross-GPU do desktop inteiro pelo cabo Thunderbolt.

Projetado para ser executado em **trilhas paralelas por várias LLMs/agentes**, minimizando conflitos de merge através de contratos de interface congelados na Fase 0.

---

## 1. Por que isso é necessário (fatos já medidos)

| Cenário na TCL 4K@120Hz (RTX 4090) | Patches atuais (Direct Scanout + Cópia Parcial) | Composição Per-GPU |
|---|---|---|
| Jogo Vulkan Wayland tela cheia na 4090 | **120 FPS (0 cópias)** | **120 FPS (0 cópias)** |
| Desktop parado / digitar / janelas pequenas | **120 FPS, 4090 a 0–29%** | **120 FPS, 4090 ~1–5%** |
| **Arrastar janela grande / vídeo 4K / scroll pesado** | **Perde quadros** (3–4 GB/s > teto 1,6–2,0 GB/s do link Gen2) | **120 FPS fluido (0 cópias se app na 4090)** |
| Jogos OpenGL / XWayland na 4090 | Ainda sofre cópia PRIME | **0 cópias** (buffer fica na VRAM da 4090) |
| Janela da iGPU arrastada para a TCL | Cópia da tela inteira suja | Copia **só os pixels daquela janela** (e só quando ela mudar) |

---

## 2. Arquitetura Alvo

```
                   ┌──────────────────────────────────────┐
                   │   Hyprland (Core / Layout / Input)   │
                   └──────────────────┬───────────────────┘
                                      │
                       ┌──────────────┴──────────────┐
                       ▼                             ▼
        ┌─────────────────────────────┐  ┌─────────────────────────────┐
        │ CHyprGLRenderer (GPU AMD)   │  │ CHyprGLRenderer (GPU 4090)  │
        │ - EGLDisplay/Context (card1)│  │ - EGLDisplay/Context (card0)│
        │ - Shaders / Blur / FBOs     │  │ - Shaders / Blur / FBOs     │
        │ - Swapchain Samsung (card1) │  │ - Swapchain TCL (card0)     │
        └──────────────┬──────────────┘  └──────────────┬──────────────┘
                       │                                │
                       └──────────────┬─────────────────┘
                                      ▼
                     ┌────────────────────────────────┐
                     │ IHLBuffer / CDMABuffer         │
                     │ map<GPU*, SP<ITexture>>        │
                     │ - Mesma GPU: EGLImage direto   │
                     │ - Outra GPU: staging LINEAR    │
                     │   ou readback sob demanda      │
                     └────────────────────────────────┘
```

### Princípios arquiteturais (lições do KWin `!7101`/`!9668` e COSMIC/Smithay)
1. **1 contexto EGL por GPU DRM ativa** (`dev_t` / `CDRMBackend*`), nunca misturar `GLuint` entre contextos.
2. **Troca de contexto (`eglMakeCurrent`) no máximo 1 vez por monitor por frame** (no `beginRender` do monitor), nunca por janela.
3. **Alocação nativa de swapchain:** no Aquamarine, um monitor composto pela própria GPU aloca o swapchain **direto na GPU dele** e **desliga** `shouldBlit()` para aquela saída.
4. **Cópia cross-GPU apenas por buffer de cliente que cruza de GPU**, não por frame inteiro de 4K.

---

## 3. Fase 0 — Congelamento de Contratos (OBRIGATÓRIA antes de paralelizar)

**1 LLM arquiteta (1 sessão curta).** Define e commita apenas os headers/assinaturas base para que todas as outras LLMs trabalhem sem colidir:

1. **`Render::CGPUDeviceID` / `CGLDeviceContext`** (novo header `src/render/gl/GLDeviceContext.hpp`):
   - Encapsula `EGLDisplay`, `EGLContext`, `EGLConfig`, `drmFD`, `dev_t`, shaders, VAO/VBO, blur provider e extensões GL que hoje vivem como membros globais em `CHyprOpenGLImpl`.
2. **`Render::IHyprRenderer::rendererFor(PHLMONITOR)` / `rendererFor(Aquamarine::CDRMBackend*)`**:
   - Mantém `g_pHyprRenderer` como fachada/roteador (evita reescrever as 597 chamadas de uma vez!) enquanto expõe o contexto ativo da GPU do monitor em `CRenderContext`.
3. **`IHLBuffer::textureFor(dev_t gpu)`** (em `src/protocols/types/Buffer.hpp`):
   - Mantém `m_texture` legado como atalho para a GPU principal e adiciona cache por GPU (`std::unordered_map<dev_t, SP<Render::ITexture>>`).
4. **Flag no Aquamarine (`IOutput::SState` / `CDRMOutput::setLocalComposition(bool)`)**:
   - Permite o Hyprland avisar ao Aquamarine: *"este monitor secundário está sendo composto na própria GPU — aloque o swapchain nela e pule `shouldBlit()`"*.

> **Regra de ouro para paralelismo:** só liberar as Trilhas A–E depois que a Fase 0 compilar limpa (mesmo com implementações *stub* delegando tudo à GPU principal).

---

## 4. Trilhas Paralelas (podem rodar em 4–5 LLMs ao mesmo tempo!)

Cada trilha tem **dono exclusivo de arquivos** (zero conflito de merge entre LLMs) e roda em seu próprio `git worktree` ou branch:

### Trilha A — Aquamarine: Swapchain Nativo por GPU + Cursor Limpo
- **Arquivos exclusivos:** `aquamarine-0.16.0/src/backend/drm/DRM.{cpp,hpp}`, `include/aquamarine/backend/DRM.hpp`
- **Escopo:**
  1. Adicionar `CDRMOutput::setNativeComposition(bool)` (ou opção no `CSwapchain` / `CDRMOutput`): quando ativo numa GPU secundária, `swapchain` usa `backend->rendererState.allocator` (da 4090) em vez de `primaryAllocator` (da AMD), e `commitState` / `prepareAsyncCommitData` pulam o `blit` cross-GPU (escanando direto o buffer composto pela 4090!).
  2. Garantir que `CDRMBackend` exponha o `EGLDisplay` / render node FD de cada GPU secundária para o Hyprland criar seu contexto GL (ou compartilhar `GBM` device).
  3. Manter o fallback de cópia parcial intacto para GPUs sem composição local (compatibilidade).
- **Critério de pronto:** Aquamarine compila, testes `attachments`/`output` passam, e em modo `nativeComposition=false` o comportamento é 100% idêntico ao atual.

### Trilha B — Hyprland: Desacoplar `CHyprOpenGLImpl` em Instâncias por GPU
- **Arquivos exclusivos:** `Hyprland-0.57.2/src/render/OpenGL.{cpp,hpp}`, `src/render/gl/GLDeviceContext.{cpp,hpp}`, `src/render/Shader*.{cpp,hpp}`, `src/render/gl/blur/*`
- **Escopo:**
  1. Mover estado por-contexto de `CHyprOpenGLImpl` (`m_eglDisplay`, `m_eglContext`, `m_shaders`, `m_proc`, FBOs temporários, blur) para `CGLDeviceContext` (1 instância para AMD `card1`, 1 instância para NVIDIA `card0`).
  2. Garantir que `makeEGLCurrent(device)` troque o contexto de forma barata (checando se já está ativo) e restaure corretamente.
  3. Compilar shaders e inicializar `IGLBlurProvider` sob demanda na primeira vez que um monitor de uma GPU secundária for ativado (evita custo/VRAM se a 4090 não tiver monitor ativo — ótimo para o **Modo IA**!).
- **Critério de pronto:** Hyprland sobe e renderiza normal na GPU única usando `CGLDeviceContext` (zero regressão visual).

### Trilha C — Hyprland: Cache de Texturas por GPU + Staging Cross-GPU Inteligente
- **Arquivos exclusivos:** `Hyprland-0.57.2/src/protocols/types/Buffer.{cpp,hpp}`, `src/protocols/types/DMABuffer.{cpp,hpp}`, `src/render/gl/GLTexture.{cpp,hpp}`, `src/render/gl/GLForeignTexture.{cpp,hpp}`
- **Escopo:**
  1. Implementar `textureFor(dev_t gpu)` em `IHLBuffer` / `CDMABuffer`:
     - **Mesma GPU do buffer:** importa `dma-buf` direto via `eglCreateImageKHR` naquela GPU (zero cópia!).
     - **GPU diferente, buffer LINEAR importável:** importa `EGLImage` direto (como AMD → NVIDIA já faz hoje).
     - **GPU diferente, buffer não-importável (ex.: NVIDIA block-linear → AMD):** usa `CGLForeignTexture` otimizado (ler só o `damage` da superfície, não a janela inteira, ou usar staging dma-buf `LINEAR` quando possível).
  2. Garantir `invalidate()` em todas as texturas de cópia no cache quando o cliente fizer commit de novo conteúdo.
  3. Liberar texturas de cada GPU no destrutor do buffer **ativando o contexto EGL da GPU dona daquela textura** (crítico para não vazar `GLuint` nem dar crash!).
- **Critério de pronto:** Mover uma janela de um monitor para outro (e abrir overlay sobre jogo) não vaza VRAM nem trava o compositor.

### Trilha D — Hyprland: `linux-dmabuf` v6 & Feedback Inteligente por Monitor
- **Arquivos exclusivos:** `Hyprland-0.57.2/src/protocols/LinuxDMABUF.{cpp,hpp}`, `src/protocols/DRMSyncobj.{cpp,hpp}`
- **Escopo:**
  1. Anunciar **tranche de sampling** de cada GPU ativa (não só scanout) no `linux-dmabuf` v6 — assim clientes v6 (Mesa, Waybar, kitty, navegadores modernos) alocam buffers direto na GPU do monitor onde a janela está!
  2. Para clientes `< v6` (NVIDIA Vulkan WSI), enviar `main_device` = GPU do monitor em que a janela está (mesmo em modo janela, não só fullscreen!).
  3. Validar que `drm_syncobj` (explicit sync acquire + release points) sinaliza corretamente usando o sync FD da GPU que realmente compôs o monitor.
- **Critério de pronto:** App aberto na TCL aloca direto na 4090 mesmo em modo janela; app aberto na Samsung aloca na AMD.

### Trilha E — Hyprland: Recursos de UI por GPU (Decorações, Texto, Wallpaper, Screencopy)
- **Arquivos exclusivos:** `Hyprland-0.57.2/src/render/decorations/*`, `src/render/Renderer.cpp` (seção de texto/assets), `src/protocols/Screencopy*` / `ImageCopyCapture*`
- **Escopo:**
  1. Decorações de janela (títulos, sombras, bordas) e texturas geradas via Cairo/Pango (`renderText`, `loadAsset`) precisam subir para a GPU do monitor sendo desenhado (ou usar `IHLBuffer`/mapa por GPU).
  2. `Screencopy` / captura de tela / `hyprpicker`: ler o framebuffer do contexto EGL da GPU dona do monitor capturado.
- **Critério de pronto:** Waybar, wallpaper (`swaybg`), bordas, sombras, blur e prints (`grim`) funcionam idênticos na Samsung (AMD) e na TCL (4090).

---

## 5. Fase de Integração (Trilha F — 1 LLM integradora)

1. Fazer merge das Trilhas A → B → C → D → E na ordem.
2. Em `CMonitor` / `CHyprRenderer::renderMonitor`:
   - Selecionar `device = monitor->gpuDevice()`.
   - Ativar `makeEGLCurrent(device)`.
   - Renderizar todos os passes usando `textureFor(device)`.
   - Exportar explicit sync FD do contexto daquela GPU e commitar direto no `CDRMOutput` (sem blit do Aquamarine!).
3. Destruir o contexto da 4090 automaticamente quando `HDMI-A-3` for desabilitado (`disabled = true`, ex.: **Modo IA**), garantindo **0 MB de VRAM ocupada na 4090** durante inferência local.

---

## 6. Protocolo de Testes (para validar cada marco)

1. **Regressão em janela (sem mexer na TTY):**
   `TESTE_EM_JANELA=1 ~/www3/hyprland-multigpu/teste/rodar-teste.sh`
2. **Teste automatizado real na TTY3 (`teste-gpu novo`):**
   - `es2gears` 400×400 na TCL: 120 FPS.
   - `vkcube` tela cheia na 4090: 120 FPS com Direct Scanout (`0` cópias).
3. **Testes específicos da composição Per-GPU:**
   - **Arrastar janela grande rápido** na TCL 4K@120Hz: **0 frames perdidos** e uso de barramento TB3 ≈ 0%.
   - **Vídeo 4K@60/120 no navegador** na TCL: liso sem engasgos.
   - **Arrastar janela da Samsung (AMD) ↔ TCL (4090) repetidamente 20×:** sem crash, sem tela preta, sem vazamento de VRAM (`nvidia-smi` estável).
   - **Alternar Modo IA (`HDMI-A-3 disable`):** `nvidia-smi` volta para ~0–10 MiB de VRAM usada pelo Hyprland.

---

## 7. Como coordenar várias LLMs ao mesmo tempo

Se você quiser executar as trilhas em paralelo (ex.: usando `/teamwork` ou 4 janelas/worktrees):
1. **Primeiro, rode a Fase 0 com 1 LLM só** e garanta que compila.
2. Crie **worktrees Git** separados (`git worktree add ../wt-trilha-a`, `../wt-trilha-b`, etc.) — um por trilha — para que nenhuma LLM sobrescreva arquivos da outra.
3. Passe para cada LLM:
   - `CLAUDE.md` (contexto da máquina e armadilhas);
   - `ROADMAP_PER_GPU.md` (este arquivo), indicando **qual trilha** ela é dona e **quais arquivos** ela pode tocar.
4. Na integração (Trilha F), revise `git diff` por trilha, faça merge incremental e teste na sessão paralela `Hyprland (Multi-GPU)` do GDM (mantendo o `/usr/bin/Hyprland` do Arch sempre intacto como plano B).

---

## 8. Bônus Pós-Sucesso: Contribuição Upstream (Aquamarine & Hyprland)

A solução implementada é genérica para **qualquer setup multi-GPU no Linux** (notebooks híbridos Intel/AMD + NVIDIA/AMD, desktops com 2 GPUs, eGPUs TB3/TB4/USB4/OCuLink) e atende diretamente às issues abertas (`hyprwm/aquamarine#318`, `#137`, `#91`).

### Regras obrigatórias (Política de IA do Hypr — ver `CLAUDE.md §9`)
- **Nunca usar LLM para redigir** texto de PR, issue, discussão ou respostas de code review (risco de ban permanente).
- **Declarar o uso de IA** de forma transparente e dominar cada linha/decisão do diff antes de abrir o PR.
- **Rebase em `main`** e **PRs pequenos, focados e independentes** (nunca enviar um PR monolítico gigante).

### Sequência sugerida de PRs (do menor risco ao maior)
1. **PR 1 (Aquamarine):** Cópia parcial por dano (`mgpuCopyDamage` + `glScissor`) — pequeno, alto ganho imediato para qualquer eGPU/multi-GPU.
2. **PR 2 (Aquamarine):** Direct Scanout em GPU secundária (`directScanoutFB`) + fallback de cursor via *dumb buffer*.
3. **PR 3 (Hyprland):** `linux-dmabuf` v6 + feedback de scanout/sampling por monitor/janela (`LinuxDMABUF`, `DMABuffer`, `GLForeignTexture`).
4. **PR 4 (Aquamarine + Hyprland):** Composição Per-GPU completa (alinhar o design antes com os mantenedores numa discussão, usando os resultados reais medidos como justificativa).

