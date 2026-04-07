#!/usr/bin/env bash
# export_model.sh — Exporta modelo .pt para ONNX no formato DeepStream-Yolo.
#
# Usa DeepStream-Yolo/utils/export_yolov12.py que adiciona o módulo
# DeepStreamOutput → output [batch, 8400, 6] compatível com NvDsInferParseYolo.
#
# O engine TRT é gerado automaticamente pelo nvinfer na 1ª execução do ./run.sh
# (~10-15 min) e cacheado em models/polyp.engine.
#
# Uso:
#   ./tools/export_model.sh yolo12m_ft.pt

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PT_FILE="${1:-}"

if [[ -z "$PT_FILE" ]]; then
    echo "Uso: $0 <modelo.pt>"
    echo "Exemplo: $0 yolo12m_ft.pt"
    exit 1
fi

[[ -f "$PT_FILE" ]] || { echo "ERRO: arquivo não encontrado: $PT_FILE"; exit 1; }

PYTHON="$SCRIPT_DIR/venv/bin/python3"
[[ -x "$PYTHON" ]] || PYTHON=python3

EXPORT_SCRIPT="$SCRIPT_DIR/DeepStream-Yolo/utils/export_yolov12.py"
[[ -f "$EXPORT_SCRIPT" ]] || { echo "ERRO: $EXPORT_SCRIPT não encontrado."; exit 1; }

echo "========================================"
echo " zscan — Export ONNX (DeepStream-Yolo)"
echo "========================================"
echo " Modelo : $PT_FILE"
echo " Output : models/polyp.onnx"
echo " Labels : models/labels.txt"
echo "========================================"
echo ""

# Exporta ONNX com DeepStreamOutput (output [batch, 8400, 6])
"$PYTHON" "$EXPORT_SCRIPT" -w "$PT_FILE" -s 640 --dynamic

# Deriva nome do ONNX gerado (mesmo nome do .pt, extensão .onnx)
ONNX_GENERATED="${PT_FILE%.pt}.onnx"
[[ -f "$ONNX_GENERATED" ]] || { echo "ERRO: ONNX gerado não encontrado: $ONNX_GENERATED"; exit 1; }

# Move para models/ (mantém nome original do .data pois o ONNX referencia internamente)
mv "$ONNX_GENERATED" "$SCRIPT_DIR/models/polyp.onnx"
if [[ -f "${ONNX_GENERATED}.data" ]]; then
    mv "${ONNX_GENERATED}.data" "$SCRIPT_DIR/models/${ONNX_GENERATED}.data"
    echo "✓ ONNX salvo em models/polyp.onnx + models/${ONNX_GENERATED}.data"
else
    echo "✓ ONNX salvo em models/polyp.onnx"
fi

# Move labels.txt se gerado
if [[ -f "labels.txt" ]]; then
    mv labels.txt "$SCRIPT_DIR/models/labels.txt"
    echo "✓ Labels salvas em models/labels.txt"
fi

# Apaga engine antigo para forçar recompilação via NvDsInferYoloCudaEngineGet
if [[ -f "$SCRIPT_DIR/models/polyp.engine" ]]; then
    rm "$SCRIPT_DIR/models/polyp.engine"
    echo "✓ Engine antigo removido (será recompilado na próxima execução do ./run.sh)"
fi

echo ""
echo "Próximo passo: ./run.sh"
echo "(nvinfer compila o engine automaticamente na 1ª execução — aguarde ~10-15 min)"