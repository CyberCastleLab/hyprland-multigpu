#!/usr/bin/env bash
# perfilar-hyprland.sh: raio-X completo de 10s enquanto você reproduz um gargalo (ex.: resize de janela).
# Coleta: PerGpuProf (FPS/us por monitor), /tmp/hypr-stalls.log (>=15ms), nvidia-smi dmon,
#         nó de render de cada app aberto e (opcionalmente) perf top-functions do Hyprland.
#
# Uso:
#   ./teste/perfilar-hyprland.sh [segundos=10] [rotulo]
#   sudo ./teste/perfilar-hyprland.sh 10 resize-nemo   # inclui pilha completa de CPU via perf
set -euo pipefail

DUR="${1:-10}"
LABEL="${2:-captura}"
TS="$(date '+%Y%m%d-%H%M%S')"
OUT="/tmp/perfil-hyprland-${LABEL}-${TS}.txt"
PID="$(pidof Hyprland | awk '{print $1}' || true)"

if [[ -z "$PID" ]]; then
    echo "ERRO: processo Hyprland não encontrado." >&2
    exit 1
fi

# Descobrir usuário dono do Hyprland (funciona com ou sem sudo)
HL_USER="$(ps -o user= -p "$PID" | tr -d ' ')"
HL_UID="$(id -u "$HL_USER")"
LOG="$(ls -t /run/user/"$HL_UID"/hypr/*/hyprland.log 2>/dev/null | head -n1 || true)"

STALL_FILE="/tmp/hypr-stalls.log"
STALL_LINES_BEFORE=0
[[ -f "$STALL_FILE" ]] && STALL_LINES_BEFORE="$(wc -l < "$STALL_FILE")"

rm -f /tmp/hypr-pergpu-prof.log
touch /tmp/hypr-pergpu-prof.enable

TMP_DMON="$(mktemp)"
TMP_PERF="$(mktemp /tmp/hypr-perf.XXXXXX.data)"
trap 'rm -f "$TMP_DMON" "$TMP_PERF" /tmp/hypr-pergpu-prof.enable' EXIT

echo ">>> Perfilando Hyprland (PID $PID) por ${DUR}s [$LABEL] — reproduza o lag AGORA!"

# 1. nvidia-smi dmon em paralelo
nvidia-smi dmon -s pucmt -c "$DUR" > "$TMP_DMON" 2>/dev/null &
DMON_PID=$!

# 2. perf em paralelo (se tiver permissão)
PERF_OK=0
if command -v perf >/dev/null 2>&1; then
    PARANOID="$(cat /proc/sys/kernel/perf_event_paranoid 2>/dev/null || echo 4)"
    if [[ "$(id -u)" -eq 0 ]] || [[ "$PARANOID" -le 1 ]]; then
        perf record -F 999 -g --call-graph dwarf,16384 -p "$PID" -o "$TMP_PERF" -- sleep "$DUR" >/dev/null 2>&1 &
        PERF_PID=$!
        PERF_OK=1
    fi
fi

wait "$DMON_PID" 2>/dev/null || true
if ((PERF_OK)); then
    wait "$PERF_PID" 2>/dev/null || true
fi
rm -f /tmp/hypr-pergpu-prof.enable

{
    echo "================================================================"
    echo "  PERFIL HYPRLAND MULTI-GPU | $LABEL | $(date '+%Y-%m-%d %H:%M:%S') | ${DUR}s"
    echo "================================================================"

    echo ""
    echo "=== 1. RTX 4090 (nvidia-smi dmon) ==="
    awk '
    /^[^#]/ {
        n++; pwr += $2; sm += $5; mem += $6; rx += $16; tx += $17
        if ($5 > max_sm) max_sm = $5
        if ($16 > max_rx) max_rx = $16
        if ($17 > max_tx) max_tx = $17
    }
    END {
        if (n > 0) {
            printf "  SM Util:   avg %5.1f%% | max %3d%%\n", sm/n, max_sm
            printf "  MEM Util:  avg %5.1f%%\n", mem/n
            printf "  Power:     avg %5.1f W\n", pwr/n
            printf "  PCIe RX:   avg %6.1f MB/s | max %4d MB/s\n", rx/n, max_rx
            printf "  PCIe TX:   avg %6.1f MB/s | max %4d MB/s\n", tx/n, max_tx
        }
    }' "$TMP_DMON"
    echo "  P-state atual: $(nvidia-smi --query-gpu=pstate,clocks.mem,clocks.gr --format=csv,noheader 2>/dev/null || echo n/a)"

    echo ""
    echo "=== 2. PerGpuProf (FPS e tempos em us) ==="
    if [[ -f /tmp/hypr-pergpu-prof.log ]]; then
        cat /tmp/hypr-pergpu-prof.log
    else
        echo "  (nenhuma amostra gerada)"
    fi

    echo ""
    echo "=== 3. Stalls >= 15 ms ocorridos DURANTE a captura ==="
    if [[ -f "$STALL_FILE" ]]; then
        NEW_STALLS="$(tail -n +"$((STALL_LINES_BEFORE + 1))" "$STALL_FILE")"
        if [[ -n "$NEW_STALLS" ]]; then
            echo "$NEW_STALLS" | sort -t: -k2 -nr | head -n 30
        else
            echo "  (ZERO stalls >= 15 ms durante os ${DUR}s!)"
        fi
    else
        echo "  (/tmp/hypr-stalls.log ainda não existe)"
    fi

    echo ""
    echo "=== 4. Processos GPU na RTX 4090 vs AMD ==="
    nvidia-smi pmon -c 1 2>/dev/null | sed 's/^/  /' || true
    for p in $(pgrep -f "type=gpu-process" 2>/dev/null || true); do
        nodes="$(ls -l /proc/"$p"/fd 2>/dev/null | grep -oE 'renderD[0-9]+' | sort -u | tr '\n' ' ')"
        [[ -n "$nodes" ]] && echo "  GPU-proc PID $p ($(cat /proc/"$p"/comm 2>/dev/null)): $nodes"
    done

    echo ""
    echo "=== 5. Top funções de CPU no Hyprland (perf) ==="
    if ((PERF_OK)) && [[ -s "$TMP_PERF" ]]; then
        perf report -i "$TMP_PERF" --stdio --no-children --percent-limit 1.5 --sort overhead,dso,symbol 2>/dev/null | head -n 45
    else
        echo "  (não coletado — rode com sudo para incluir pilha completa do perf)"
    fi

    echo "================================================================"
} | tee "$OUT"

echo "Relatório salvo em: $OUT"
