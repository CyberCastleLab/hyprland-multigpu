#!/usr/bin/env bash
# Compila sonda_pres (ritmo de apresentação visto por um cliente Wayland) e sonda_lat (latência de um trabalho GL mínimo).
#   sonda_pres [quadros=600] [atraso_ms=0] [lado=256] [modo=0]
#     modo 0: cliente no ritmo do frame callback; modo 1: só envia o próximo quadro depois que o anterior foi apresentado
#     (é o que o EGL da NVIDIA faz quando o compositor oferece wp_fifo). SEQ=1 imprime a sequência de intervalos.
#   sonda_lat /dev/dri/renderD129   (com __EGL_VENDOR_LIBRARY_FILENAMES do fornecedor certo)
set -euo pipefail
cd "$(dirname "$0")"
W=/usr/share/wayland-protocols
for p in stable/xdg-shell/xdg-shell stable/presentation-time/presentation-time; do
    b=$(basename "$p")
    wayland-scanner client-header "$W/$p.xml" "$b-client.h"
    wayland-scanner private-code "$W/$p.xml" "$b.c"
done
gcc -O2 -o sonda_pres sonda_pres.c xdg-shell.c presentation-time.c -lwayland-client
gcc -O2 -o sonda_lat sonda_lat.c -lEGL -lGLESv2 -lgbm
echo "ok: sonda_pres sonda_lat"
