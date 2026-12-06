#!/usr/bin/env bash
# medir-ritmo.sh — mede o agendamento de composição do monitor em foco com experimentos/sonda_pres.
# Não usa GPU do cliente (buffers SHM de 256x256), então isola o compositor. Leva ~1 min.
# Rode com o foco na TV que quer medir. É o teste de aceitação para qualquer mudança no MonitorFrameScheduler:
#   - "1 vblank %" deve ficar perto de 100 em todas as linhas;
#   - "envio->tela" deve ficar perto de 1 período (8,3 ms na TCL), não de 2.
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="$BASE/experimentos/sonda_pres"
[[ -x "$S" ]] || "$BASE/experimentos/compilar-sondas.sh" >/dev/null

MON="$(hyprctl monitors -j | jq -r '.[] | select(.focused) | .name')"
COMMIT="$(git -C "$BASE/Hyprland-0.57.2" rev-parse --short HEAD 2>/dev/null || echo '?')"
EXE="$(readlink "/proc/$(pidof Hyprland | awk '{print $1}')/exe" 2>/dev/null || true)"
echo "monitor em foco: $MON | HEAD do código: $COMMIT | binário em execução: ${EXE##*/}"
[[ "$EXE" == *deleted* ]] && echo "AVISO: o binário em execução é mais antigo que o que está no disco (reinicie a sessão para medir o HEAD)."

linha() { # rótulo, quadros, atraso_ms, modo
    local out
    out="$(timeout 30 "$S" "$2" "$3" 256 "$4" 2>/dev/null || true)"
    local um c2p
    um="$(sed -n 's/.*1 vblank [0-9]* (\([0-9]*\)%).*/\1/p' <<<"$out")"
    c2p="$(sed -n 's/.*commit -> na tela (compositor) *mediana *\([0-9.]*\).*/\1/p' <<<"$out")"
    printf "  %-52s 1 vblank %3s%% | envio->tela %5s ms\n" "$1" "${um:-?}" "${c2p:-?}"
}

echo "-- cliente sozinho"
linha "ritmo de frame callback, commit imediato" 400 0 0
for d in 1 2 3 4 5 6 7; do
    linha "espera a apresentação (como EGL NVIDIA/FIFO), ${d} ms" 300 "$d" 1
done

echo "-- com outro cliente animando no mesmo monitor"
timeout 40 "$S" 20000 0 256 0 >/dev/null 2>&1 &
BG=$!
sleep 1.5
for d in 1 3 5; do
    linha "espera a apresentação, ${d} ms" 300 "$d" 1
done
kill "$BG" 2>/dev/null || true
