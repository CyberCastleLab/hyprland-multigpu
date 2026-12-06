#!/usr/bin/env bash
# Diagnóstico rápido para validar a composição per-GPU (Trilha F) na sessão Hyprland (Multi-GPU).
# Verifica: versão do Hyprland, modo/taxa dos monitores, uso/VRAM da RTX 4090 e se houve algum
# EGL (blit) cross-GPU no log da sessão atual.
set -u

echo "=== Hyprland ==="
hyprctl version | head -n 2

echo
echo "=== Monitores ==="
hyprctl monitors | grep -E "^Monitor |@|directScanout|hardwareCursors|currentFormat"

echo
echo "=== RTX 4090 (nvidia-smi) ==="
nvidia-smi --query-gpu=name,utilization.gpu,utilization.memory,memory.used,pstate --format=csv

echo
echo "=== Log da sessão (composição nativa vs blit) ==="
LOG="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr/${HYPRLAND_INSTANCE_SIGNATURE:-}/hyprland.log"
if [ -r "$LOG" ]; then
    echo "Log: $LOG"
    echo "  native per-GPU composition ativado : $(grep -c 'Enabled native per-GPU composition' "$LOG" 2>/dev/null || echo 0)"
    echo "  commits sem blit (native)          : $(grep -c 'native per-GPU composition, scanning out without a blit' "$LOG" 2>/dev/null || echo 0)"
    echo "  blits cross-GPU (EGL blit)         : $(grep -c 'EGL (blit):' "$LOG" 2>/dev/null || echo 0)"
    echo "  erros EGL/DRM                      : $(grep -cE 'ERR from aquamarine|EGL.*failed' "$LOG" 2>/dev/null || echo 0)"
else
    echo "(log não encontrado em $LOG)"
fi
