#!/usr/bin/env bash
# Mede a sessão de teste com a TCL na RTX 4090. Roda sozinho ao abrir a sessão (ver teste.lua);
# com --sair, fecha a sessão no fim. Os resultados vão para teste/logs/medicoes.txt.
#  1) área de trabalho: uma janela pequena animada (es2gears, desenhada pela placa do mini PC)
#     enquanto se mede o uso da 4090, que é quem recebe as cópias da tela
#  2) jogo: o vkcube na 4090 em tela cheia, em quadros por segundo
SAIR=0; [ "${1:-}" = "--sair" ] && { SAIR=1; shift; }
N=${1:-1200}
LOGS="$HOME/www3/hyprland-multigpu/teste/logs"; mkdir -p "$LOGS"
QUEM=$(hyprctl version 2>/dev/null | head -1 | grep -o "branch [^ ]*")
[ -n "${AQ_MGPU_FULL_COPY:-}" ] && QUEM="$QUEM (cópia inteira forçada)"

sleep 6   # a TV leva uns segundos para mostrar imagem depois da troca de modo

# 1) área de trabalho
nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits -lms 500 > "$LOGS/uso-4090.txt" 2>/dev/null &
SMI=$!
sleep 2
timeout 12 stdbuf -oL es2gears_wayland > "$LOGS/es2gears.txt" 2>&1
kill $SMI 2>/dev/null; wait $SMI 2>/dev/null
USO=$(awk 'NR>4 {s+=$1; n++} END {if (n) printf "%.0f%%", s/n; else print "?"}' "$LOGS/uso-4090.txt")
GEARS=$(grep -o "= *[0-9.]* FPS" "$LOGS/es2gears.txt" | tail -1 | tr -d '= ')

# 2) jogo
IDX=$(vulkaninfo --summary 2>/dev/null | awk '/^GPU[0-9]+:/{g=$1; sub("GPU","",g); sub(":","",g)} /deviceName.*NVIDIA/{print g; exit}')
JOGO="sem NVIDIA no Vulkan"
if [ -n "$IDX" ]; then
    ( sleep 5; hyprctl monitors > "$LOGS/monitores-durante-medicao.txt" 2>&1 ) &
    t0=$(date +%s.%N)
    vkcube --wsi wayland --gpu_number "$IDX" --c "$N" > "$LOGS/vkcube.txt" 2>&1
    t1=$(date +%s.%N)
    wait
    DIRETO=$(grep -m1 "directScanoutTo" "$LOGS/monitores-durante-medicao.txt" | tr -d '\t ')
    JOGO=$(python3 -c "n=$N; d=$t1-$t0; print(f'{n/d:.0f} fps')")" ($DIRETO)"
fi
TELA=$(grep -m1 -E "^Monitor" "$LOGS/monitores-durante-medicao.txt" 2>/dev/null)

echo "$(date +%H:%M) | $QUEM | $TELA | área de trabalho: 4090 a $USO, janela a $GEARS | jogo: $JOGO" | tee -a "$LOGS/medicoes.txt"

[ "$SAIR" = 1 ] && hyprctl dispatch 'hl.dsp.exit()' > /dev/null 2>&1
