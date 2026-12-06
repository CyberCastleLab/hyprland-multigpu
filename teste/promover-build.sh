#!/usr/bin/env bash
# promover-build.sh — Promove build/Hyprland para um slot isolado prefix/slots/<commit>/{bin/Hyprland,lib/}.
# Mantém o nome do executável como `Hyprland` (para `pidof Hyprland` funcionar), congela libaquamarine +
# libs voláteis do Arch dentro de cada slot (rollback 100% isolado), e limpa o commit da lista bad-slots.
# Uso: ./teste/promover-build.sh [--skip-test]
set -euo pipefail

BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="${BASE}/Hyprland-0.57.2"
SRC="${REPO}/build/Hyprland"
PREFIX_LIB="${BASE}/prefix/lib"
SLOTS_DIR="${BASE}/prefix/slots"
BIN_DIR="${BASE}/prefix/bin"
BAD_SLOTS_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/hyprland-multigpu-bad-slots"
SKIP_TEST=0
[[ "${1:-}" == "--skip-test" ]] && SKIP_TEST=1

if [[ ! -x "$SRC" ]]; then
    echo "ERRO: binário não encontrado em $SRC" >&2
    exit 1
fi

COMMIT="$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)"
if ! git -C "$REPO" diff --quiet 2>/dev/null; then
    COMMIT="${COMMIT}-dirty"
fi

# Se o mesmo commit já é o slot atual, cria um slot com sufixo de timestamp para preservar o anterior intacto
CUR_LINK="${SLOTS_DIR}/current"
PREV_LINK="${SLOTS_DIR}/previous"
SLOT_ID="$COMMIT"
if [[ -L "$CUR_LINK" && "$(readlink "$CUR_LINK")" == "$SLOT_ID" ]]; then
    SLOT_ID="${COMMIT}-$(date +%H%M%S)"
fi

SLOT_DIR="${SLOTS_DIR}/${SLOT_ID}"
SLOT_BIN_DIR="${SLOT_DIR}/bin"
SLOT_LIB_DIR="${SLOT_DIR}/lib"
DEST="${SLOT_BIN_DIR}/Hyprland"

mkdir -p "$SLOT_BIN_DIR" "$SLOT_LIB_DIR" "$BIN_DIR"

echo ">> Copiando $SRC -> $DEST ..."
TMP="${DEST}.tmp.$$"
cp -f "$SRC" "$TMP"
chmod 755 "$TMP"
mv -f "$TMP" "$DEST"

# Congela libaquamarine (do prefix/lib) + bibliotecas voláteis do Arch dentro do próprio slot,
# garantindo que cada slot (current e previous) seja 100% autossuficiente e imune a `pacman -Syu`.
echo ">> Congelando libaquamarine e libs voláteis em ${SLOT_LIB_DIR}..."
BUNDLED_COUNT=0
while IFS= read -r line; do
    soname="$(awk '{print $1}' <<<"$line")"
    target="$(awk '{print $3}' <<<"$line")"
    [[ -z "$target" || ! -f "$target" ]] && continue
    case "$soname" in
        libaquamarine.so* | libhypr*.so.* | libabsl_*.so.* | libicu*.so.* | libjxl*.so.* | liblua.so.* | libre2.so.* | libSPIRV*.so* | libtomlplusplus.so.* | libmuparser.so.* | libxml2.so.* | libzip.so.* | libmagic.so.* | libwebp.so.* | libsharpyuv.so.* | librsvg-2.so.*)
            cp -Lf "$target" "${SLOT_LIB_DIR}/${soname}.tmp.$$"
            mv -f "${SLOT_LIB_DIR}/${soname}.tmp.$$" "${SLOT_LIB_DIR}/${soname}"
            BUNDLED_COUNT=$((BUNDLED_COUNT + 1))
            ;;
    esac
done < <(LD_LIBRARY_PATH="${PREFIX_LIB}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" ldd "$DEST")
echo ">> ${BUNDLED_COUNT} bibliotecas congeladas em ${SLOT_LIB_DIR}."

if command -v patchelf >/dev/null 2>&1; then
    patchelf --set-rpath '$ORIGIN/../lib' "$DEST"
fi

# Validação básica do binário usando exclusivamente as libs do próprio slot
if ! LD_LIBRARY_PATH="${SLOT_LIB_DIR}" "$DEST" --version >/dev/null 2>&1; then
    echo "ERRO: $DEST --version falhou! Abortando promoção." >&2
    rm -rf "$SLOT_DIR"
    exit 1
fi

if (( ! SKIP_TEST )) && [[ -n "${WAYLAND_DISPLAY:-}" ]] && [[ -f "${BASE}/teste/teste.lua" ]]; then
    echo ">> Executando smoke test aninhado (timeout 12s)..."
    rc=0
    LD_LIBRARY_PATH="${SLOT_LIB_DIR}" timeout 12s "$DEST" --config "${BASE}/teste/teste.lua" >/dev/null 2>&1 || rc=$?
    if (( rc != 124 && rc != 0 )); then
        echo "ERRO: teste aninhado falhou com código $rc! Abortando promoção." >&2
        rm -rf "$SLOT_DIR"
        exit 1
    fi
fi

# Atualiza symlinks atômicos current / previous
if [[ -L "$CUR_LINK" ]]; then
    OLD_SLOT="$(readlink "$CUR_LINK")"
    if [[ "$OLD_SLOT" != "$SLOT_ID" && -x "${SLOTS_DIR}/${OLD_SLOT}/bin/Hyprland" ]]; then
        ln -sfn "$OLD_SLOT" "$PREV_LINK"
        echo ">> previous -> ${OLD_SLOT}"
    fi
fi

ln -sfn "$SLOT_ID" "$CUR_LINK"
echo ">> current  -> ${SLOT_ID}"

# Symlinks de compatibilidade em prefix/bin
ln -sfn "../slots/current/bin/Hyprland" "${BIN_DIR}/Hyprland-atual"
if [[ -L "$PREV_LINK" ]]; then
    ln -sfn "../slots/previous/bin/Hyprland" "${BIN_DIR}/Hyprland-anterior"
fi

# Remove este slot da lista de bad-slots se estiver presente
if [[ -f "$BAD_SLOTS_FILE" ]]; then
    grep -vxF "$SLOT_ID" "$BAD_SLOTS_FILE" > "${BAD_SLOTS_FILE}.tmp.$$" || true
    mv -f "${BAD_SLOTS_FILE}.tmp.$$" "$BAD_SLOTS_FILE"
fi

# Limpa slots antigos que não sejam current nem previous (economiza ~600 MB por slot)
CUR_KEEP="$(readlink "$CUR_LINK" 2>/dev/null || true)"
PREV_KEEP="$(readlink "$PREV_LINK" 2>/dev/null || true)"
for d in "${SLOTS_DIR}"/*; do
    [[ -d "$d" && ! -L "$d" ]] || continue
    name="$(basename "$d")"
    if [[ "$name" != "$CUR_KEEP" && "$name" != "$PREV_KEEP" ]]; then
        echo ">> Removendo slot obsoleto: ${name}"
        rm -rf "$d"
    fi
done

ls -la "$CUR_LINK" "$PREV_LINK" 2>/dev/null || true
