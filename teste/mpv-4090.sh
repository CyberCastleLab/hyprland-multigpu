#!/usr/bin/env bash
# mpv-4090.sh: abre o mpv na placa que compõe o monitor em foco.
#
# Na TCL ligada na RTX 4090 (HDMI-A-3): decodifica (NVDEC) e renderiza (Vulkan) na própria 4090,
# para o vídeo não atravessar o cabo Thunderbolt. Em qualquer outro monitor (Samsung, HDMI-A-1):
# usa a configuração normal (~/.config/mpv/mpv.conf: VA-API + OpenGL na AMD).
#
# Não altera ~/.config/mpv/mpv.conf: as opções vão na linha de comando, que tem precedência sobre
# ele só nelas (vo, gpu-api, vulkan-device, hwdec); o resto do mpv.conf continua valendo.
#
# Uso: mpv-4090.sh [--force-4090] [--dry-run] [argumentos do mpv...]
#   --force-4090  usa a 4090 mesmo sem a TCL em foco
#   --dry-run     só mostra o comando, sem abrir o mpv
# Variáveis: MPV4090_CONECTOR (padrão HDMI-A-3),
#            MPV4090_VULKAN_DEVICE (padrão "NVIDIA GeForce RTX 4090"; lista: mpv --vulkan-device=help)
set -euo pipefail

CONECTOR_4090="${MPV4090_CONECTOR:-HDMI-A-3}"
VULKAN_DEVICE="${MPV4090_VULKAN_DEVICE:-NVIDIA GeForce RTX 4090}"

uso() {
    sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
}

# Nome do monitor em foco, via hyprctl. Tenta "activemonitor" e, se a versão não o tiver (o
# Hyprland 0.57.2 desta máquina responde "unknown request"), o monitor com focused=true.
monitor_em_foco() {
    command -v hyprctl >/dev/null && command -v jq >/dev/null || return 1

    local json
    if json=$(hyprctl activemonitor -j 2>/dev/null) && jq -er '.name // empty' <<<"$json" 2>/dev/null; then
        return 0
    fi

    json=$(hyprctl monitors -j 2>/dev/null) || return 1
    jq -er 'first(.[] | select(.focused == true) | .name)' <<<"$json" 2>/dev/null
}

forcar=0
simular=0
args=()
while (($#)); do
    case "$1" in
        --force-4090) forcar=1 ;;
        --dry-run) simular=1 ;;
        -h | --help)
            uso
            exit 0
            ;;
        # o "--" vai junto para o mpv, que também o usa para separar opções de arquivos
        --)
            args+=("$@")
            break
            ;;
        *) args+=("$1") ;;
    esac
    shift
done

usar_4090=$forcar
if ((forcar)); then
    echo "mpv-4090: --force-4090, usando a RTX 4090" >&2
elif foco=$(monitor_em_foco); then
    if [[ $foco == "$CONECTOR_4090" ]]; then
        usar_4090=1
        echo "mpv-4090: monitor em foco $foco (RTX 4090): decodificando e renderizando na 4090" >&2
    else
        echo "mpv-4090: monitor em foco $foco: configuração padrão do mpv" >&2
    fi
else
    echo "mpv-4090: não consegui ler o monitor em foco (hyprctl/jq); configuração padrão do mpv" >&2
fi

if ((usar_4090)); then
    cmd=(mpv --vo=gpu-next --gpu-api=vulkan "--vulkan-device=$VULKAN_DEVICE" --hwdec=nvdec "${args[@]}")
else
    cmd=(mpv "${args[@]}")
fi

if ((simular)); then
    printf '%q ' "${cmd[@]}"
    echo
    exit 0
fi

exec "${cmd[@]}"
