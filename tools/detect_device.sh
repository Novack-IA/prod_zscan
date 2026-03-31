#!/usr/bin/env bash
# detect_device.sh — Detecta o dispositivo V4L2 da placa de captura USB.
#
# Uso: ./tools/detect_device.sh
#
# Lista todos os dispositivos /dev/video* e exibe seus nomes e formatos
# suportados. Útil para preencher VIDEO_DEVICE em configs/app.env.

set -euo pipefail

echo "=== Dispositivos V4L2 disponíveis ==="
echo ""

if ! command -v v4l2-ctl &>/dev/null; then
    echo "ERRO: v4l2-ctl não encontrado. Instale com: sudo apt install v4l-utils"
    exit 1
fi

devices=$(ls /dev/video* 2>/dev/null || true)

if [[ -z "$devices" ]]; then
    echo "Nenhum dispositivo /dev/video* encontrado."
    exit 1
fi

for dev in $devices; do
    echo "----------------------------------------------"
    echo "Dispositivo: $dev"
    v4l2-ctl --device="$dev" --info 2>/dev/null | grep -E "Driver name|Card type|Bus info" | sed 's/^/  /'
    echo "  Formatos suportados:"
    v4l2-ctl --device="$dev" --list-formats-ext 2>/dev/null \
        | grep -E "Pixel Format|Size|Interval" \
        | sed 's/^/    /' \
        || echo "    (sem formatos listados)"
    echo ""
done

echo "----------------------------------------------"
echo "Dica: defina VIDEO_DEVICE=<dispositivo> em configs/app.env"
echo "      Prefira formatos NV12 quando disponíveis."
