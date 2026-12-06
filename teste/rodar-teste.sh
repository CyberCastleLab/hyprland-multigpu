#!/usr/bin/env bash
# Roda TODOS os testes em sequência e mostra o resumo no fim (uns 2 minutos, não precisa tocar em nada):
#   1. Hyprland modificado
#   2. Hyprland modificado com a cópia inteira (para medir só a otimização da cópia parcial)
#   3. Hyprland do sistema (como é hoje)
# Rode num terminal de texto (Ctrl+Alt+F3, entre com usuário e senha): teste-gpu
# Antes: TCL no HDMI da RTX 4090. Não instala nada no sistema.
# Só um dos testes: teste-gpu novo | teste-gpu inteira | teste-gpu original
set -u
BASE="$HOME/www3/hyprland-multigpu"
NOVO="$BASE/Hyprland-0.57.2/build/Hyprland"
LOGS="$BASE/teste/logs"
mkdir -p "$LOGS"

if [ -n "${WAYLAND_DISPLAY:-}" ] && [ -z "${TESTE_EM_JANELA:-}" ]; then # TESTE_EM_JANELA=1: ensaio numa janela
    echo "Rode isto num terminal de texto (Ctrl+Alt+F3), não dentro da sessão gráfica."
    exit 1
fi

roda() { # $1 = nome, $2 = binário, $3 = "inteira" para forçar a cópia inteira
    echo ">> Teste: $1 (a TV pisca e mostra o teste; espere voltar para cá)"
    local log="$LOGS/hyprland-$1-$(date +%Y%m%d-%H%M%S).log"
    if [ "${3:-}" = inteira ]; then
        AQ_MGPU_FULL_COPY=1 HYPRLAND_TRACE=1 timeout 180 "$2" --config "$BASE/teste/teste.lua" > "$log" 2>&1
    else
        HYPRLAND_TRACE=1 timeout 180 "$2" --config "$BASE/teste/teste.lua" > "$log" 2>&1
    fi
    sleep 3
}

ANTES=$(wc -l < "$LOGS/medicoes.txt" 2>/dev/null || echo 0)

case "${1:-tudo}" in
    novo) roda novo "$NOVO" ;;
    inteira) roda inteira "$NOVO" inteira ;;
    original) roda original /usr/bin/Hyprland ;;
    *)
        roda novo "$NOVO"
        roda inteira "$NOVO" inteira
        roda original /usr/bin/Hyprland
        ;;
esac

echo
echo "===== RESULTADOS ====="
tail -n +$((ANTES + 1)) "$LOGS/medicoes.txt" 2>/dev/null || echo "(nenhuma medição foi gravada)"
echo "======================"
echo "Pronto. Digite exit e aperte Ctrl+Alt+F2 para voltar."
