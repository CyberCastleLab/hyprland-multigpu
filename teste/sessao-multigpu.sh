#!/usr/bin/env bash
# sessao-multigpu.sh — Wrapper de sessão seguro para Hyprland multi-GPU.
# Tenta iniciar prefix/bin/Hyprland-atual; em caso de crash rápido (<30 s), faz fallback automático
# para prefix/bin/Hyprland-anterior e, em seguida, para /usr/bin/Hyprland.
#
# Para ativar no GDM (requer sudo):
#   sudo sed -i 's|^Exec=.*|Exec=/home/redspectrum/www3/hyprland-multigpu/teste/sessao-multigpu.sh|' /usr/share/wayland-sessions/hyprland-multigpu.desktop
set -u

BASE="/home/redspectrum/www3/hyprland-multigpu"
BIN_DIR="${BASE}/prefix/bin"
CUR="${BIN_DIR}/Hyprland-atual"
PREV="${BIN_DIR}/Hyprland-anterior"
STOCK="/usr/bin/Hyprland"
STATE_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/hyprland-multigpu-crashes"
mkdir -p "$(dirname "$STATE_FILE")"

crashes=0
[[ -f "$STATE_FILE" ]] && crashes="$(cat "$STATE_FILE" 2>/dev/null || echo 0)"
[[ "$crashes" =~ ^[0-9]+$ ]] || crashes=0

choose_binary() {
    if (( crashes == 0 )) && [[ -x "$CUR" ]]; then
        echo "$CUR"
    elif (( crashes <= 1 )) && [[ -x "$PREV" ]]; then
        echo "$PREV"
    elif [[ -x "$CUR" && crashes == 0 ]]; then
        echo "$CUR"
    else
        echo "$STOCK"
    fi
}

BIN="$(choose_binary)"
T0="$(date +%s)"

# Se um `pacman -Syu` futuro mudar o SONAME de alguma dependência transitiva (ex.: libicu/libjxl),
# ativa LD_LIBRARY_PATH=prefix/lib automaticamente para usar as libs congeladas em prefix/lib.
LAUNCH_ENV=()
if [[ "$BIN" == "${BIN_DIR}/"* ]] && ldd "$BIN" 2>/dev/null | grep -q "not found"; then
    LAUNCH_ENV=(env "LD_LIBRARY_PATH=${BASE}/prefix/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}")
fi

if command -v start-hyprland >/dev/null 2>&1; then
    "${LAUNCH_ENV[@]}" start-hyprland --path "$BIN" "$@"
    RC=$?
else
    "${LAUNCH_ENV[@]}" "$BIN" "$@"
    RC=$?
fi

T1="$(date +%s)"
UPTIME=$((T1 - T0))

if (( RC != 0 && UPTIME < 30 )); then
    crashes=$((crashes + 1))
    echo "$crashes" > "$STATE_FILE"
else
    echo 0 > "$STATE_FILE"
fi

exit "$RC"
