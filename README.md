# Hyprland Multi-GPU (Per-GPU Native Composition + 4K@120Hz eGPU)

Patches, arquitetura, sondas de medição e ferramentas de operação para rodar **Hyprland 0.57.2** + **Aquamarine 0.16.0** com **composição nativa por GPU** em sistemas híbridos iGPU + eGPU (ex.: **AMD Radeon 680M** + **NVIDIA RTX 4090 via Thunderbolt 3**).

- **Sem cópia 4K pelo cabo Thunderbolt** em janelas nativas e tela cheia.
- **119,5 FPS compostos** (em janela) e **119,88 FPS em Direct Scanout** na TV 4K@120Hz ligada na eGPU.
- **Latência envio → tela reduzida pela metade** (`15,9 ms → 8,2 ms`) via `late_latch` v2 + `CommitTiming` + grade de fase de vblank.
- **0 stalls ≥ 8 ms** nos cenários `nativo`, `cross` e `shm`.
- **Modo IA = 0 MiB de VRAM na 4090** (destruição automática de contextos EGL/Vulkan quando nenhuma saída usa a eGPU).
- **Imune ao `pacman -Syu` / `yay`:** isolamento de 87 bibliotecas voláteis em `prefix/lib` + wrapper de sessão com rollback automático.

---

## Benchmarks Medidos no Hardware Real

Hardware de referência: Minisforum UM690 (Ryzen 9 6900HX + Radeon 680M) + RTX 4090 eGPU (Thunderbolt 3, 20 Gb/s, driver NVIDIA open `620.85.02`), TV Samsung 4K@60Hz na iGPU (`HDMI-A-1`) + TV TCL C6K 4K@120Hz na 4090 (`HDMI-A-3`).

| Métrica na TCL 4K@120Hz (`HDMI-A-3`) | Hyprland Stock / Inicial | Atual (`76ad5a5` + `c271bcc`) |
|---|---:|---:|
| Jogo em tela cheia (Direct Scanout) | 9 FPS | **119,88 FPS** |
| Janela composta NVIDIA (`es2gears`) | 61–86 FPS | **113–119,5 FPS** |
| Latência envio → tela (frame callback) | 15,76 ms | **8,14 ms** |
| Cliente FIFO/NVIDIA 3 ms (com outro animando) | 0% em 1 vblank | **77–82% em 1 vblank** |
| Stalls ≥ 8 ms (`nativo` / `cross` / `shm`) | 6 / 9 / 584 | **0 / 0 / 0** |
| Banda TB3 no cenário nativo | 574 MB/s (ruído) | **3–6 MB/s** |
| VRAM na 4090 em Modo IA | ~400+ MiB | **0 MiB** |

---

## Estrutura do Repositório

| Caminho | O que contém |
|---|---|
| [`wiki/index.html`](wiki/index.html) | **Wiki interativa de engenharia** (tema escuro, offline): explorador da hierarquia em 6 camadas, ciclo de 8,33 ms em SVG, 3 caminhos de frame e guia operacional |
| [`patches/aquamarine-0.16.0-multigpu-scanout-direto.patch`](patches/aquamarine-0.16.0-multigpu-scanout-direto.patch) | Patch limpo de **6 arquivos (71 KB)** contra `aquamarine v0.16.0` (swapchain nativo per-GPU, `directScanoutFB`, cursor HW em GPU secundária, cópia parcial) |
| [`patches/hyprland-0.57.2-multigpu-v6.patch`](patches/hyprland-0.57.2-multigpu-v6.patch) | Patch completo contra `Hyprland v0.57.2` (composição per-GPU, `linux-dmabuf` v6, `GLForeignTexture` + `GLVulkanCopy`, `late_latch` v2, `CommitTiming`, grade de vblank, circuit breaker) |
| [`teste/`](teste/) | `regressao-real.sh` (mediana de 3 runs em workspaces isolados), `medir-ritmo.sh`, `promover-build.sh` (congelamento de libs + links atômicos) e `sessao-multigpu.sh` (rollback automático) |
| [`experimentos/`](experimentos/) | Código-fonte das sondas em C/C++ (`sonda_pres`, `sonda_lat`, `sonda_dmabuf`, `sonda_vk_dmabuf`, `sonda_scissor`) e `compilar-sondas.sh` |
| [`medicoes.txt`](medicoes.txt) | Histórico de medições reproduzíveis por commit |
| [`ARQUITETURA_MULTIGPU.md`](ARQUITETURA_MULTIGPU.md) | Documentação técnica detalhada da arquitetura |

---

## Como Aplicar e Compilar

```bash
# 1. Clonar bases exatas
git clone --branch v0.16.0 https://github.com/hyprwm/aquamarine.git aquamarine-0.16.0
git clone --branch v0.57.2 https://github.com/hyprwm/Hyprland.git Hyprland-0.57.2

# 2. Aplicar os patches
git -C aquamarine-0.16.0 apply ../patches/aquamarine-0.16.0-multigpu-scanout-direto.patch
git -C Hyprland-0.57.2 apply ../patches/hyprland-0.57.2-multigpu-v6.patch

# 3. Compilar e instalar Aquamarine em prefixo local (não toca em /usr)
P="$PWD/prefix"
cmake -S aquamarine-0.16.0 -B aquamarine-0.16.0/build -G Ninja -DCMAKE_INSTALL_PREFIX="$P"
cmake --build aquamarine-0.16.0/build -j8 && cmake --install aquamarine-0.16.0/build

# 4. Compilar Hyprland apontando RPATH para prefix/lib
PKG_CONFIG_PATH="$P/lib/pkgconfig:$P/share/pkgconfig" \
cmake -S Hyprland-0.57.2 -B Hyprland-0.57.2/build -G Ninja \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_INSTALL_PREFIX="$P" \
  -DNO_HYPRPM=ON -DBUILD_TESTING=OFF \
  -DCMAKE_BUILD_RPATH="$P/lib" -DCMAKE_INSTALL_RPATH="$P/lib" \
  -DPython3_EXECUTABLE=/usr/bin/python3
cmake --build Hyprland-0.57.2/build -j12

# 5. Promover build e congelar libs voláteis (imune ao pacman -Syu)
./teste/promover-build.sh
```

---

## Chaves de A/B em Tempo Real (sem reiniciar o Hyprland)

```bash
echo "late_latch" > /tmp/hypr-pergpu-disable   # desliga recurso ao vivo (poll 500 ms)
rm -f /tmp/hypr-pergpu-disable                 # religa tudo
```

Flags suportadas: `late_latch`, `backpressure`, `direct_linear`, `async_zc`, `vulkan_copy`, `feedback2a`, `async_pbo`, `priority_120hz`, `rtkit`.

## Licença

Os patches seguem a licença **BSD-3-Clause** dos projetos originais Hyprland e Aquamarine.
