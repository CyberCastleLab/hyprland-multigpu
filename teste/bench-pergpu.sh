#!/usr/bin/env bash
# Benchmark objetivo de performance Per-GPU (antes vs depois das otimizações A1-A4)
# Uso: ./teste/bench-pergpu.sh [segundos=10] [rotulo]
set -euo pipefail

DUR="${1:-10}"
LABEL="${2:-snapshot}"
LOG=$(ls -t /run/user/"$(id -u)"/hypr/*/hyprland.log 2>/dev/null | head -n1 || true)
PID=$(pidof Hyprland | awk '{print $1}' || true)

echo "============================================================"
echo "  BENCH PER-GPU | $LABEL | $(date '+%Y-%m-%d %H:%M:%S') | ${DUR}s"
echo "============================================================"

if [[ -n "$LOG" ]]; then
    LIBINPUT_BEFORE=$(grep -c "libinput.*lagging behind" "$LOG" 2>/dev/null || true)
    PAGEFLIP_BEFORE=$(grep -c "Cannot commit when a page-flip is awaiting" "$LOG" 2>/dev/null || true)
    CURSOR_BEFORE=$(grep -c "Cursor buffer imported into KMS" "$LOG" 2>/dev/null || true)
else
    LIBINPUT_BEFORE=0; PAGEFLIP_BEFORE=0; CURSOR_BEFORE=0
fi

TMP_DMON=$(mktemp)
trap 'rm -f "$TMP_DMON"' EXIT

echo "Coletando nvidia-smi dmon por ${DUR}s..."
nvidia-smi dmon -s pucmt -c "$DUR" > "$TMP_DMON" 2>/dev/null || true

awk '
/^[^#]/ {
    n++
    pwr += $2; sm += $5; mem += $6; rx += $16; tx += $17
    if ($5 > max_sm) max_sm = $5
    if ($16 > max_rx) max_rx = $16
    if ($17 > max_tx) max_tx = $17
}
END {
    if (n > 0) {
        printf "RTX 4090 (%ds):\n", n
        printf "  SM Util:   avg %5.1f%% | max %3d%%\n", sm/n, max_sm
        printf "  MEM Util:  avg %5.1f%%\n", mem/n
        printf "  Power:     avg %5.1f W\n", pwr/n
        printf "  PCIe RX:   avg %6.1f MB/s | max %4d MB/s\n", rx/n, max_rx
        printf "  PCIe TX:   avg %6.1f MB/s | max %4d MB/s\n", tx/n, max_tx
    } else {
        print "RTX 4090: sem amostras"
    }
}' "$TMP_DMON"

if [[ -n "$PID" ]]; then
    echo "Hyprland (PID $PID): $(ps -o pcpu=,pmem=,rss= -p "$PID" | awk '{printf "CPU %.1f%% | MEM %.1f%% (%.0f MiB)", $1, $2, $3/1024}')"
fi

if [[ -n "$LOG" ]]; then
    LIBINPUT_AFTER=$(grep -c "libinput.*lagging behind" "$LOG" 2>/dev/null || true)
    PAGEFLIP_AFTER=$(grep -c "Cannot commit when a page-flip is awaiting" "$LOG" 2>/dev/null || true)
    CURSOR_AFTER=$(grep -c "Cursor buffer imported into KMS" "$LOG" 2>/dev/null || true)
    echo "Eventos no hyprland.log durante os ${DUR}s:"
    echo "  libinput lagging:          $((LIBINPUT_AFTER - LIBINPUT_BEFORE)) (total: $LIBINPUT_AFTER)"
    echo "  page-flip awaiting errors: $((PAGEFLIP_AFTER - PAGEFLIP_BEFORE)) (total: $PAGEFLIP_AFTER)"
    echo "  cursor KMS imports:        $((CURSOR_AFTER - CURSOR_BEFORE)) (total: $CURSOR_AFTER)"
fi

if command -v hyprctl >/dev/null 2>&1; then
    echo "Monitores:"
    hyprctl monitors | grep -E "^Monitor|directScanout|solitary|active workspace" | sed 's/^/  /'
fi
echo "============================================================"
