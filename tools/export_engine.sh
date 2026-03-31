#!/usr/bin/env bash
# export_engine.sh — Converte modelo ONNX para TensorRT Engine FP16 na Jetson.
#
# Pré-requisitos:
#   - ONNX exportado da máquina de treino (via Ultralytics):
#       yolo export model=seu_modelo.pt format=onnx imgsz=640 simplify=True
#   - Copiar o .onnx para models/ neste repositório
#
# Uso:
#   ./tools/export_engine.sh models/polyp.onnx
#   ./tools/export_engine.sh models/polyp.onnx 640   # tamanho de entrada customizado
#
# Saída:
#   models/polyp.engine  (FP16, otimizado para esta Jetson)
#
# IMPORTANTE: O .engine é gerado especificamente para o hardware onde roda.
# Não transfira engines entre Jetsons de modelos/JetPack diferentes.

set -euo pipefail

ONNX_FILE="${1:-}"
INPUT_SIZE="${2:-640}"

if [[ -z "$ONNX_FILE" ]]; then
    echo "Uso: $0 <modelo.onnx> [input_size]"
    echo "Exemplo: $0 models/polyp.onnx 640"
    exit 1
fi

if [[ ! -f "$ONNX_FILE" ]]; then
    echo "ERRO: arquivo não encontrado: $ONNX_FILE"
    exit 1
fi

ENGINE_FILE="${ONNX_FILE%.onnx}.engine"

echo "========================================"
echo " zscan — Export TensorRT Engine FP16"
echo "========================================"
echo " ONNX  : $ONNX_FILE"
echo " Engine: $ENGINE_FILE"
echo " Input : ${INPUT_SIZE}x${INPUT_SIZE}"
echo "========================================"
echo ""
echo "Isso pode levar vários minutos na primeira execução."
echo "O engine gerado é específico para esta Jetson."
echo ""

# Verifica trtexec
TRTEXEC=$(command -v trtexec || echo "/usr/src/tensorrt/bin/trtexec")
if [[ ! -x "$TRTEXEC" ]]; then
    echo "ERRO: trtexec não encontrado."
    echo "      Verifique a instalação do TensorRT: ls /usr/src/tensorrt/bin/"
    exit 1
fi

echo "Usando trtexec: $TRTEXEC"
echo ""

"$TRTEXEC" \
    --onnx="$ONNX_FILE" \
    --fp16 \
    --saveEngine="$ENGINE_FILE" \
    --minShapes=images:1x3x${INPUT_SIZE}x${INPUT_SIZE} \
    --optShapes=images:1x3x${INPUT_SIZE}x${INPUT_SIZE} \
    --maxShapes=images:1x3x${INPUT_SIZE}x${INPUT_SIZE} \
    --workspace=2048 \
    --verbose

echo ""
echo "========================================"
echo " Engine gerado com sucesso!"
echo " Arquivo: $ENGINE_FILE"
echo "========================================"
echo ""
echo "Próximo passo: atualize MODEL_ENGINE em configs/app.env"
echo "  MODEL_ENGINE=$ENGINE_FILE"
