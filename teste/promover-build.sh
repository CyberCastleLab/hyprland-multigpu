#!/usr/bin/env bash
# promover-build.sh — Promove build/Hyprland para prefix/bin/Hyprland-atual com backup em Hyprland-anterior.
# Evita que a sessão use um binário em meio ao link ou um build quebrado sem rollback.
# Uso: ./teste/promover-build.sh [--skip-test]
set -euo pipefail

BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="${BASE}/Hyprland-0.57.2"
SRC="${REPO}/build/Hyprland"
BIN_DIR="${BASE}/prefix/bin"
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

mkdir -p "$BIN_DIR"
DEST="${BIN_DIR}/Hyprland-${COMMIT}"
TMP="${DEST}.tmp.$$"

echo ">> Copiando $SRC -> $DEST ..."
cp -f "$SRC" "$TMP"
chmod 755 "$TMP"
mv -f "$TMP" "$DEST"

# Congela bibliotecas voláteis do Arch (hypr*, abseil, icu, jxl, lua, re2, SPIRV, etc.) em prefix/lib
# para que `pacman -Syu` / `yay` possa atualizar /usr/bin/Hyprland e o sistema livremente sem quebrar
# o binário multi-GPU por troca de SONAME. Libs de driver/GPU/kernel/glibc/Wayland/X11 ficam no sistema.
LIB_DIR="${BASE}/prefix/lib"
mkdir -p "$LIB_DIR"
echo ">> Congelando libs voláteis em ${LIB_DIR}..."
BUNDLED_COUNT=0
while IFS= read -r line; do
    soname="$(awk '{print $1}' <<<"$line")"
    target="$(awk '{print $3}' <<<"$line")"
    [[ -z "$target" || ! -f "$target" ]] && continue
    [[ "$target" == "${LIB_DIR}/"* ]] && continue
    case "$soname" in
        libhypr*.so.* | libabsl_*.so.* | libicu*.so.* | libjxl*.so.* | liblua.so.* | libre2.so.* | libSPIRV*.so* | libtomlplusplus.so.* | libmuparser.so.* | libxml2.so.* | libzip.so.* | libmagic.so.* | libwebp.so.* | libsharpyuv.so.* | librsvg-2.so.*)
            cp -Lf "$target" "${LIB_DIR}/${soname}.tmp.$$"
            mv -f "${LIB_DIR}/${soname}.tmp.$$" "${LIB_DIR}/${soname}"
            BUNDLED_COUNT=$((BUNDLED_COUNT + 1))
            ;;
    esac
done < <(ldd "$DEST")
echo ">> ${BUNDLED_COUNT} bibliotecas voláteis congeladas em ${LIB_DIR}."

# Validação básica do binário (carregamento de libs/rpath + --version)
if ! "$DEST" --version >/dev/null 2>&1; then
    echo "ERRO: $DEST --version falhou! Abortando promoção." >&2
    rm -f "$DEST"
    exit 1
fi

if (( ! SKIP_TEST )) && [[ -n "${WAYLAND_DISPLAY:-}" ]] && [[ -f "${BASE}/teste/teste.lua" ]]; then
    echo ">> Executando smoke test aninhado (timeout 20s)..."
    if ! timeout 20s "$DEST" --config "${BASE}/teste/teste.lua" >/dev/null 2>&1; then
        rc=$?
        if (( rc != 124 && rc != 0 )); then
            echo "ERRO: teste aninhado falhou com código $rc! Abortando promoção." >&2
            exit 1
        fi
    fi
fi

CUR_LINK="${BIN_DIR}/Hyprland-atual"
PREV_LINK="${BIN_DIR}/Hyprland-anterior"

if [[ -L "$CUR_LINK" ]]; then
    OLD_TARGET="$(readlink "$CUR_LINK")"
    if [[ "$OLD_TARGET" != "$(basename "$DEST")" && -x "${BIN_DIR}/${OLD_TARGET}" ]]; then
        ln -sfn "$OLD_TARGET" "$PREV_LINK"
        echo ">> Hyprland-anterior -> ${OLD_TARGET}"
    fi
fi

ln -sfn "$(basename "$DEST")" "$CUR_LINK"
echo ">> Promovido: Hyprland-atual -> $(basename "$DEST")"
ls -la "$CUR_LINK" "$PREV_LINK" 2>/dev/null || true
