#!/usr/bin/env bash
# teste/churn-test.sh — Cenário de rotatividade (abrir, redimensionar, fechar janelas)
# para capturar travamentos reais de preparo de recursos (import dmabuf, SHM, shaders)
# que não aparecem no regressao-real.sh estático.
set -euo pipefail

export HYPRLAND_INSTANCE_SIGNATURE="${HYPRLAND_INSTANCE_SIGNATURE:-$(ls -1t "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr" | head -n1)}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-1}"

ROUNDS="${1:-5}"
STALL_LOG="/tmp/hypr-stalls.log"
PROF_LOG="/tmp/hypr-pergpu-prof.log"

PREV_TCL=$(hyprctl monitors -j | jq -r '.[] | select(.name=="HDMI-A-3") | .activeWorkspace.id // empty')
PREV_SAM=$(hyprctl monitors -j | jq -r '.[] | select(.name=="HDMI-A-1") | .activeWorkspace.id // empty')

pids=()
cleanup() {
    rm -f /tmp/hypr-pergpu-prof.enable
    for p in "${pids[@]:-}"; do
        kill "$p" 2>/dev/null || true
    done
    wait "${pids[@]:-}" 2>/dev/null || true
    if [[ -n "${PREV_TCL:-}" ]]; then
        hyprctl dispatch 'hl.dsp.focus({ monitor = "HDMI-A-3" })' >/dev/null 2>&1 || true
        hyprctl dispatch "hl.dsp.focus({ workspace = \"$PREV_TCL\" })" >/dev/null 2>&1 || true
    fi
    if [[ -n "${PREV_SAM:-}" ]]; then
        hyprctl dispatch 'hl.dsp.focus({ monitor = "HDMI-A-1" })' >/dev/null 2>&1 || true
        hyprctl dispatch "hl.dsp.focus({ workspace = \"$PREV_SAM\" })" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

STALL_L0=0
[[ -f "$STALL_LOG" ]] && STALL_L0=$(wc -l < "$STALL_LOG")
: > "$PROF_LOG"
touch /tmp/hypr-pergpu-prof.enable

echo "=== churn-test.sh: $ROUNDS rodadas de abrir/tiling/fechar na TCL (WS 91) ==="
hyprctl dispatch 'hl.dsp.focus({ monitor = "HDMI-A-3" })' >/dev/null
hyprctl dispatch 'hl.dsp.focus({ workspace = "91" })' >/dev/null
sleep 0.2

for ((r = 1; r <= ROUNDS; r++)); do
    # Abre 2 clientes GL/Vulkan na 4090 para forçar criação, resize de tiling e destruição de dmabufs
    __NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia \
        __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/10_nvidia.json \
        es2gears_wayland >/dev/null 2>&1 &
    p1=$!; pids+=("$p1")
    sleep 0.45

    __NV_PRIME_RENDER_OFFLOAD=1 __VK_LAYER_NV_optimus=NVIDIA_only \
        VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json \
        vkcube --wsi wayland --present_mode 2 >/dev/null 2>&1 &
    p2=$!; pids+=("$p2")
    sleep 0.45

    # Exercita import de dmabuf AB4H (RGBA16F) do mpv Vulkan + resize de tiling na 4090
    MPV_TARGET_GPU=nvidia ~/.local/bin/mpv --no-audio --hwdec=no \
        "av://lavfi:testsrc2=size=1920x1080:rate=30" >/dev/null 2>&1 &
    p3=$!; pids+=("$p3")
    sleep 0.90

    kill "$p1" "$p2" "$p3" 2>/dev/null || true
    wait "$p1" "$p2" "$p3" 2>/dev/null || true
    pids=()
    sleep 0.25
done

rm -f /tmp/hypr-pergpu-prof.enable
sleep 0.2

echo ""
echo "=== Novos stalls (>= 8 ms) durante o churn ==="
if [[ -f "$STALL_LOG" ]]; then
    DELTA=$(tail -n +$((STALL_L0 + 1)) "$STALL_LOG")
    if [[ -n "$DELTA" ]]; then
        printf '%s\n' "$DELTA"
        echo "--- Total de linhas STALL: $(printf '%s\n' "$DELTA" | grep -c ' STALL ' || true) ---"
    else
        echo "(0 stalls >= 8 ms)"
    fi
else
    echo "($STALL_LOG ausente)"
fi

echo ""
echo "=== PerGpuProf (resumo HDMI-A-3) ==="
grep -E "monitor HDMI-A-3|makeDeviceCurrent" "$PROF_LOG" | tail -n 10 || true
