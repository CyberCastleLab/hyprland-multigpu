#!/usr/bin/env bash
# sessao-multigpu.sh — Wrapper de sessão seguro para Hyprland multi-GPU com slots isolados.
# Usa prefix/slots/current/bin/Hyprland (nome de processo = `Hyprland`, mantendo `pidof Hyprland` funcional).
# Cada slot carrega suas próprias bibliotecas em <slot>/lib/ (imune a `pacman -Syu` e rollback isolado).
# Em caso de crash rápido (<30 s), marca o slot específico como ruim em ~/.cache/hyprland-multigpu-bad-slots
# (sem zerar quando o fallback cai no /usr/bin/Hyprland, evitando loop infinito de crash no login).
#
# Para ativar no GDM (requer sudo):
#   sudo sed -i "s|^Exec=.*|Exec=$(pwd)/teste/sessao-multigpu.sh|" /usr/share/wayland-sessions/hyprland-multigpu.desktop
set -u

BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SLOTS_DIR="${BASE}/prefix/slots"
CUR_LINK="${SLOTS_DIR}/current"
PREV_LINK="${SLOTS_DIR}/previous"
STOCK="/usr/bin/Hyprland"
BAD_SLOTS_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/hyprland-multigpu-bad-slots"
mkdir -p "$(dirname "$BAD_SLOTS_FILE")"

is_bad_slot() {
    local slot_id="$1"
    [[ -f "$BAD_SLOTS_FILE" ]] && grep -qxF "$slot_id" "$BAD_SLOTS_FILE"
}

mark_bad_slot() {
    local slot_id="$1"
    if ! is_bad_slot "$slot_id"; then
        echo "$slot_id" >> "$BAD_SLOTS_FILE"
    fi
}

CHOSEN_SLOT=""
CHOSEN_BIN=""
CHOSEN_LIB=""

try_slot() {
    local link_path="$1"
    [[ -L "$link_path" ]] || return 1
    local slot_id
    slot_id="$(readlink "$link_path")"
    local bin="${SLOTS_DIR}/${slot_id}/bin/Hyprland"
    local lib="${SLOTS_DIR}/${slot_id}/lib"
    [[ -x "$bin" ]] || return 1
    if is_bad_slot "$slot_id"; then
        return 1
    fi
    CHOSEN_SLOT="$slot_id"
    CHOSEN_BIN="$bin"
    CHOSEN_LIB="$lib"
    return 0
}

if ! try_slot "$CUR_LINK" && ! try_slot "$PREV_LINK"; then
    # Fallback para compatibilidade legada (antes da migração para slots) ou stock
    if [[ -x "${BASE}/prefix/bin/Hyprland-atual" ]] && ! is_bad_slot "legacy-atual"; then
        CHOSEN_SLOT="legacy-atual"
        CHOSEN_BIN="${BASE}/prefix/bin/Hyprland-atual"
        CHOSEN_LIB="${BASE}/prefix/lib"
    else
        CHOSEN_SLOT=""
        CHOSEN_BIN="$STOCK"
        CHOSEN_LIB=""
    fi
fi

LAUNCH_ENV=()
# Só injeta LD_LIBRARY_PATH se o binário não resolver alguma lib via seu próprio RUNPATH ($ORIGIN/../lib),
# evitando poluir o ambiente dos aplicativos filhos com bibliotecas congeladas do compositor.
if [[ -n "$CHOSEN_LIB" && -d "$CHOSEN_LIB" ]] && ldd "$CHOSEN_BIN" 2>/dev/null | grep -q "not found"; then
    LAUNCH_ENV=(env "LD_LIBRARY_PATH=${CHOSEN_LIB}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}")
fi

T0="$(date +%s)"
if command -v start-hyprland >/dev/null 2>&1; then
    "${LAUNCH_ENV[@]}" start-hyprland --path "$CHOSEN_BIN" "$@"
    RC=$?
else
    "${LAUNCH_ENV[@]}" "$CHOSEN_BIN" "$@"
    RC=$?
fi
T1="$(date +%s)"
UPTIME=$((T1 - T0))

# Só marca bad-slot se o binário que crashou foi um slot customizado.
# Uma sessão saudável no /usr/bin/Hyprland NUNCA apaga bad-slots, evitando loop no próximo login.
if [[ -n "$CHOSEN_SLOT" && "$RC" -ne 0 && "$UPTIME" -lt 30 ]]; then
    mark_bad_slot "$CHOSEN_SLOT"
fi

exit "$RC"
