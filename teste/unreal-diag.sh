#!/usr/bin/env bash
# unreal-diag.sh — abre o Unreal (Wayland nativo, na 4090) registrando tudo o que é preciso para
# descobrir por que os cliques não chegam ao editor. Não muda nada no sistema.
#
# Uso:  teste/unreal-diag.sh [projeto.uproject]
#   1. espere o editor abrir;
#   2. clique 5 vezes devagar no MESMO lugar (ex.: menu "File"), depois 5 vezes no meio do viewport;
#   3. feche o editor (Super+Q ou o X).
# Saída em teste/logs/unreal-diag-<hora>/ :
#   wayland.log   mensagens Wayland de ponteiro/janela/escala trocadas com o Hyprland
#   unreal.log    log do Unreal com LogLinuxWindow=VeryVerbose (coordenadas do mouse vistas pelo Slate)
#   hypr.log      a cada 1 s: posição do cursor, janela ativa e janelas do UnrealEditor segundo o Hyprland
set -euo pipefail

BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJ="${1:-$HOME/Documents/Unreal Projects/MyProject/MyProject.uproject}"
OUT="$BASE/teste/logs/unreal-diag-$(date +%H%M%S)"
mkdir -p "$OUT"

{
    echo "== monitores"
    hyprctl monitors -j | jq -c '.[] | {name, x, y, width, height, scale, focused}'
    echo "== regras/versão"
    hyprctl version | head -n 3
} >"$OUT/hypr.log" 2>&1

(
    while sleep 1; do
        {
            echo "-- $(date +%T.%N | cut -c1-12) cursor=$(hyprctl cursorpos 2>/dev/null)"
            hyprctl activewindow -j 2>/dev/null | jq -c '{class, title, at, size, floating, xwayland}' || true
            hyprctl clients -j 2>/dev/null |
                jq -c '.[] | select(.class == "UnrealEditor") | {title, at, size, floating, mapped, hidden, monitor, focusHistoryID}' || true
        } >>"$OUT/hypr.log" 2>&1
    done
) &
AMOSTRA=$!
trap 'kill "$AMOSTRA" 2>/dev/null || true' EXIT

echo ">> Gravando em $OUT"
echo ">> Clique 5x no menu File, 5x no meio do viewport, depois feche o editor."

# WAYLAND_DEBUG=1 escreve no stderr; guardamos só o que interessa (ponteiro, foco, janelas, escala).
WAYLAND_DEBUG=1 "$HOME/.local/bin/unreal-editor" "$PROJ" \
    -LogCmds="LogLinuxWindow VeryVerbose, LogLinux Verbose" \
    -abslog="$OUT/unreal.log" \
    2> >(grep --line-buffered -E 'wl_pointer|wl_seat|xdg_toplevel|xdg_popup|xdg_surface|wl_surface#[0-9]+\.(enter|leave|preferred_buffer_scale|set_input_region|set_buffer_scale)|fractional_scale|wp_viewport|wl_output|zxdg_output|xdg_activation|pointer_constraints|relative_pointer|wl_display#1\.error' >"$OUT/wayland.log") \
    >/dev/null || true

sleep 0.5
echo ">> Pronto. Arquivos:"
ls -la "$OUT"
