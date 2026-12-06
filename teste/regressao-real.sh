#!/usr/bin/env bash
# regressao-real.sh — Suíte determinística de regressão no hardware real (TCL 4K@120Hz + Samsung 4K@60Hz).
# Usa workspaces vazios dedicados (91/92), janelas flutuantes de tamanho fixo (1280x720) e mediana de N execuções.
# Cenários:
#   nativo : AMD->Samsung, NV->TCL (1280x720 flutuantes)
#   cross  : AMD->TCL, NV->Samsung (1280x720 flutuantes — sem saturar TB3 em 4K cheio)
#   shm    : llvmpipe/wl_shm na TCL e na Samsung (1280x720 flutuantes — exercita SurfaceState:updateSHM)
# Uso: regressao-real.sh [DUR=14] [CENARIO=nativo|cross|shm] [RUNS=3]
# Grava 1 linha (mediana) por execução em /home/redspectrum/www3/hyprland-multigpu/medicoes.txt
set -euo pipefail

BASE="/home/redspectrum/www3/hyprland-multigpu"
OUT="${BASE}/medicoes.txt"
DUR="${1:-14}"
CENARIO="${2:-nativo}"
RUNS="${3:-3}"
WIN_W=1280
WIN_H=720
WS_DED_TCL=91
WS_DED_SAM=92

if [[ "$CENARIO" != "nativo" && "$CENARIO" != "cross" && "$CENARIO" != "shm" ]]; then
    echo "ERRO: cenário inválido '$CENARIO' (use: nativo | cross | shm)" >&2
    exit 1
fi

HPID="$(pidof Hyprland 2>/dev/null | awk '{print $1}')"
if [[ -z "$HPID" ]]; then
    echo "ERRO: Hyprland não está rodando." >&2
    exit 1
fi

# Autodetecta HYPRLAND_INSTANCE_SIGNATURE se não estiver no ambiente ou estiver obsoleto
if [[ -z "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] || ! hyprctl monitors -j >/dev/null 2>&1; then
    HYPR_SIG="$(tr '\0' '\n' < "/proc/${HPID}/environ" 2>/dev/null | sed -n 's/^HYPRLAND_INSTANCE_SIGNATURE=//p' | head -n 1 || true)"
    if [[ -z "$HYPR_SIG" ]]; then
        HYPR_SIG="$(ls -td "/run/user/$(id -u)/hypr/"* 2>/dev/null | while read -r d; do [[ -S "$d/.socket.sock" ]] && basename "$d" && break; done)"
    fi
    if [[ -n "$HYPR_SIG" ]]; then
        export HYPRLAND_INSTANCE_SIGNATURE="$HYPR_SIG"
    fi
fi

COMMIT="$(git -C "$BASE/Hyprland-0.57.2" rev-parse --short HEAD 2>/dev/null || echo unknown)"
AQ_COMMIT="$(git -C "$BASE/aquamarine-0.16.0" rev-parse --short HEAD 2>/dev/null || echo unknown)"
if ! git -C "$BASE/Hyprland-0.57.2" diff --quiet 2>/dev/null; then
    COMMIT="${COMMIT}*"
fi

if ! hyprctl monitors -j | jq -e 'any(.[]; .name=="HDMI-A-3" and (.disabled|not)) and any(.[]; .name=="HDMI-A-1" and (.disabled|not))' >/dev/null 2>&1; then
    echo "ERRO: HDMI-A-3 (TCL) e HDMI-A-1 (Samsung) precisam estar ambos ativos." >&2
    exit 1
fi

ORIG_WS_TCL="$(hyprctl monitors -j | jq -r '.[] | select(.name=="HDMI-A-3") | .activeWorkspace.id')"
ORIG_WS_SAM="$(hyprctl monitors -j | jq -r '.[] | select(.name=="HDMI-A-1") | .activeWorkspace.id')"
ORIG_MON="$(hyprctl monitors -j | jq -r '.[] | select(.focused==true) | .name' | head -n 1)"
MON_TCL_ID="$(hyprctl monitors -j | jq -r '.[] | select(.name=="HDMI-A-3") | .id')"
MON_SAM_ID="$(hyprctl monitors -j | jq -r '.[] | select(.name=="HDMI-A-1") | .id')"

PIDS_TO_KILL=()
TMP_FILES=()

dispatch_lua() {
    local out
    out="$(hyprctl dispatch "$1" 2>&1)" || {
        echo "ERRO: hyprctl dispatch falhou: $1 -> $out" >&2
        return 1
    }
    if [[ "$out" != "ok" ]]; then
        echo "ERRO: hyprctl dispatch retornou '$out' para: $1" >&2
        return 1
    fi
}

cleanup() {
    rm -f /tmp/hypr-pergpu-prof.enable "${TMP_FILES[@]}" 2>/dev/null || true
    for p in "${PIDS_TO_KILL[@]}"; do
        kill "$p" 2>/dev/null || true
    done
    # Restaura workspaces originais das duas TVs
    if [[ -n "${ORIG_WS_TCL:-}" ]]; then
        hyprctl dispatch 'hl.dsp.focus({ monitor = "HDMI-A-3" })' >/dev/null 2>&1 || true
        hyprctl dispatch "hl.dsp.focus({ workspace = \"${ORIG_WS_TCL}\" })" >/dev/null 2>&1 || true
    fi
    if [[ -n "${ORIG_WS_SAM:-}" ]]; then
        hyprctl dispatch 'hl.dsp.focus({ monitor = "HDMI-A-1" })' >/dev/null 2>&1 || true
        hyprctl dispatch "hl.dsp.focus({ workspace = \"${ORIG_WS_SAM}\" })" >/dev/null 2>&1 || true
    fi
    if [[ -n "${ORIG_MON:-}" ]]; then
        hyprctl dispatch "hl.dsp.focus({ monitor = \"${ORIG_MON}\" })" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

echo ">> Iniciando regressao-real.sh (Hyprland ${COMMIT} + AQ ${AQ_COMMIT}, PID=${HPID}, cenario=${CENARIO}, ${DUR}s x ${RUNS} runs, ${WIN_W}x${WIN_H} floating)..."

# Prepara workspaces vazios dedicados nas duas TVs para isolar o ruído da sessão real
dispatch_lua 'hl.dsp.focus({ monitor = "HDMI-A-3" })'
dispatch_lua "hl.dsp.focus({ workspace = \"${WS_DED_TCL}\" })"
dispatch_lua 'hl.dsp.focus({ monitor = "HDMI-A-1" })'
dispatch_lua "hl.dsp.focus({ workspace = \"${WS_DED_SAM}\" })"
sleep 0.3

if [[ "$CENARIO" == "cross" ]]; then
    TARGET_A_WS="$WS_DED_TCL"
    TARGET_A_MON="$MON_TCL_ID"
    TARGET_B_WS="$WS_DED_SAM"
    TARGET_B_MON="$MON_SAM_ID"
else
    TARGET_A_WS="$WS_DED_SAM"
    TARGET_A_MON="$MON_SAM_ID"
    TARGET_B_WS="$WS_DED_TCL"
    TARGET_B_MON="$MON_TCL_ID"
fi

if ! command -v es2gears_wayland >/dev/null 2>&1; then
    echo "ERRO: es2gears_wayland não encontrado." >&2
    exit 1
fi

if [[ "$CENARIO" == "shm" ]]; then
    # Clientes puramente SHM (Mesa llvmpipe via wl_shm)
    env -u __NV_PRIME_RENDER_OFFLOAD -u __GLX_VENDOR_LIBRARY_NAME LIBGL_ALWAYS_SOFTWARE=1 __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json es2gears_wayland >/dev/null 2>&1 &
    PID_A=$!
    PIDS_TO_KILL+=("$PID_A")
    env -u __NV_PRIME_RENDER_OFFLOAD -u __GLX_VENDOR_LIBRARY_NAME LIBGL_ALWAYS_SOFTWARE=1 __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json es2gears_wayland >/dev/null 2>&1 &
    PID_B=$!
    PIDS_TO_KILL+=("$PID_B")
else
    # A = AMD (Mesa), B = NVIDIA (4090)
    env -u __NV_PRIME_RENDER_OFFLOAD -u __GLX_VENDOR_LIBRARY_NAME __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json es2gears_wayland >/dev/null 2>&1 &
    PID_A=$!
    PIDS_TO_KILL+=("$PID_A")
    env __NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/10_nvidia.json es2gears_wayland >/dev/null 2>&1 &
    PID_B=$!
    PIDS_TO_KILL+=("$PID_B")
fi

# Aguarda ambas as janelas aparecerem em hyprctl clients -j (até 4 s)
for _ in $(seq 1 20); do
    if hyprctl clients -j | jq -e --argjson pa "$PID_A" --argjson pb "$PID_B" 'any(.[]; .pid == $pa) and any(.[]; .pid == $pb)' >/dev/null 2>&1; then
        break
    fi
    sleep 0.2
done

# Move para os workspaces dedicados, coloca em floating e fixa tamanho 1280x720
for pair in "${PID_A}:${TARGET_A_WS}" "${PID_B}:${TARGET_B_WS}"; do
    pid="${pair%%:*}"
    ws="${pair##*:}"
    dispatch_lua "hl.dsp.window.move({ workspace = \"${ws}\", follow = false, window = \"pid:${pid}\" })"
    is_float="$(hyprctl clients -j | jq -r --argjson p "$pid" '.[] | select(.pid == $p) | .floating' | head -n 1)"
    if [[ "$is_float" != "true" ]]; then
        dispatch_lua "hl.dsp.window.float({ action = \"toggle\", window = \"pid:${pid}\" })"
    fi
    dispatch_lua "hl.dsp.window.resize({ x = ${WIN_W}, y = ${WIN_H}, relative = false, window = \"pid:${pid}\" })"
done
sleep 0.5

# Validação estrita de posicionamento
GOT_A_MON="$(hyprctl clients -j | jq -r --argjson p "$PID_A" '.[] | select(.pid == $p) | .monitor' | head -n 1)"
GOT_B_MON="$(hyprctl clients -j | jq -r --argjson p "$PID_B" '.[] | select(.pid == $p) | .monitor' | head -n 1)"
if [[ "$GOT_A_MON" != "$TARGET_A_MON" || "$GOT_B_MON" != "$TARGET_B_MON" ]]; then
    echo "ERRO: posicionamento falhou! A(pid=${PID_A}) mon=${GOT_A_MON} (esperado ${TARGET_A_MON}), B(pid=${PID_B}) mon=${GOT_B_MON} (esperado ${TARGET_B_MON})" >&2
    exit 1
fi
echo ">> Posicionamento validado (${WIN_W}x${WIN_H} floating): A(pid=${PID_A}) -> mon ${GOT_A_MON} (ws ${TARGET_A_WS}), B(pid=${PID_B}) -> mon ${GOT_B_MON} (ws ${TARGET_B_WS})"

CLK_TCK="$(getconf CLK_TCK)"
read_cpu_ticks() { awk '{print $14 + $15}' "/proc/$HPID/stat" 2>/dev/null || echo 0; }

median() {
    printf '%s\n' "$@" | sort -g | awk '
        { a[NR] = $1 }
        END {
            if (NR == 0) { print 0; exit }
            if (NR % 2 == 1) print a[(NR + 1) / 2];
            else printf "%.1f\n", (a[NR / 2] + a[NR / 2 + 1]) / 2.0;
        }'
}

ARR_TCL=()
ARR_SAM=()
ARR_STALLS=()
ARR_WORST=()
ARR_RX=()
ARR_TX=()
ARR_CPU=()

for run in $(seq 1 "$RUNS"); do
    TMP_DMON="$(mktemp /tmp/regressao-dmon.XXXXXX)"
    TMP_FILES+=("$TMP_DMON")

    STALL_LINES_BEFORE=0
    [[ -f /tmp/hypr-stalls.log ]] && STALL_LINES_BEFORE="$(wc -l < /tmp/hypr-stalls.log)"

    rm -f /tmp/hypr-pergpu-prof.log
    touch /tmp/hypr-pergpu-prof.enable

    T0_MS="$(date +%s%3N)"
    TICKS0="$(read_cpu_ticks)"

    nvidia-smi dmon -s put -c "$DUR" > "$TMP_DMON" 2>/dev/null &
    DMON_PID=$!

    sleep 2
    dispatch_lua 'hl.dsp.focus({ monitor = "HDMI-A-3" })'
    sleep 2
    dispatch_lua 'hl.dsp.focus({ monitor = "HDMI-A-1" })'
    sleep 2
    dispatch_lua 'hl.dsp.focus({ monitor = "HDMI-A-3" })'

    wait "$DMON_PID" 2>/dev/null || true

    TICKS1="$(read_cpu_ticks)"
    T1_MS="$(date +%s%3N)"
    rm -f /tmp/hypr-pergpu-prof.enable
    sleep 0.3

    CPU_NUM="$(awk -v t0="$TICKS0" -v t1="$TICKS1" -v ms0="$T0_MS" -v ms1="$T1_MS" -v hz="$CLK_TCK" 'BEGIN {
        wall = (ms1 - ms0) / 1000.0;
        if (wall <= 0) { printf "0.0"; exit }
        printf "%.1f", 100.0 * (t1 - t0) / (hz * wall);
    }')"

    read -r MISSED_TCL MISSED_SAM < <(awk '
    /monitor HDMI-A-3/ { if (match($0, /missed[[:space:]]+([0-9]+)/, m)) tcl += m[1] }
    /monitor HDMI-A-1/ { if (match($0, /missed[[:space:]]+([0-9]+)/, m)) sam += m[1] }
    END { printf "%d %d\n", tcl+0, sam+0 }
    ' /tmp/hypr-pergpu-prof.log 2>/dev/null || echo "0 0")

    read -r STALLS_8MS WORST_STALL < <(
        if [[ -f /tmp/hypr-stalls.log ]]; then
            tail -n +"$((STALL_LINES_BEFORE + 1))" /tmp/hypr-stalls.log | grep "\[pid=${HPID}\]" | awk -F':' '
                {
                    gsub(/[^0-9.]/, "", $NF);
                    v = $NF + 0;
                    c++;
                    if (v > mx) mx = v;
                }
                END { printf "%d %.1f\n", c+0, mx+0 }
            '
        else
            echo "0 0.0"
        fi
    )

    read -r RX_AVG TX_AVG < <(awk '
    !/^#/ && NF >= 12 { rx += $(NF-1); tx += $NF; n++ }
    END { if (n > 0) printf "%.0f %.0f\n", rx/n, tx/n; else printf "0 0\n" }
    ' "$TMP_DMON")

    FT_ZC_COUNT="$(awk '/FT zero-copy (draw|blit)/ { c++ } END { print c+0 }' /tmp/hypr-pergpu-prof.log 2>/dev/null || echo 0)"
    if [[ "$CENARIO" == "nativo" && "$FT_ZC_COUNT" -gt 0 ]]; then
        echo "AVISO [run ${run}]: cenario=nativo teve ${FT_ZC_COUNT} janela(s) com FT zero-copy ativo." >&2
    fi

    echo "  [run ${run}/${RUNS}] TCL_missed=${MISSED_TCL} SAM_missed=${MISSED_SAM} stalls=${STALLS_8MS} worst=${WORST_STALL}ms rx/tx=${RX_AVG}/${TX_AVG}MB/s cpu=${CPU_NUM}%"

    ARR_TCL+=("$MISSED_TCL")
    ARR_SAM+=("$MISSED_SAM")
    ARR_STALLS+=("$STALLS_8MS")
    ARR_WORST+=("$WORST_STALL")
    ARR_RX+=("$RX_AVG")
    ARR_TX+=("$TX_AVG")
    ARR_CPU+=("$CPU_NUM")
done

MED_TCL="$(median "${ARR_TCL[@]}" | awk '{printf "%d", $1+0.5}')"
MED_SAM="$(median "${ARR_SAM[@]}" | awk '{printf "%d", $1+0.5}')"
MED_STALLS="$(median "${ARR_STALLS[@]}" | awk '{printf "%d", $1+0.5}')"
MED_WORST="$(median "${ARR_WORST[@]}" | awk '{printf "%.1f", $1}')"
MED_RX="$(median "${ARR_RX[@]}" | awk '{printf "%d", $1+0.5}')"
MED_TX="$(median "${ARR_TX[@]}" | awk '{printf "%d", $1+0.5}')"
MED_CPU="$(median "${ARR_CPU[@]}" | awk '{printf "%.1f%%", $1}')"

if [[ ! -f "$OUT" ]]; then
    printf "%-18s | %20s | %24s | %10s | %13s | %11s | %8s\n" \
        "commit" "vblanks_perdidos_TCL" "vblanks_perdidos_Samsung" "stalls_8ms" "pior_stall_ms" "rxpci_txpci" "cpu_hypr" > "$OUT"
    printf -- "%s\n" "-------------------+----------------------+--------------------------+------------+---------------+-------------+---------" >> "$OUT"
fi

LABEL="${COMMIT}[${CENARIO}]"
ROW="$(printf "%-18s | %20d | %24d | %10d | %13s | %11s | %8s" \
    "$LABEL" "$MED_TCL" "$MED_SAM" "$MED_STALLS" "${MED_WORST} ms" "${MED_RX}/${MED_TX} MB/s" "$MED_CPU")"
echo "$ROW" >> "$OUT"
echo "=== RESULTADO (MEDIANA DE ${RUNS}) REGISTRADO EM $OUT ==="
tail -n 5 "$OUT"
