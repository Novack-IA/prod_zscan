#!/usr/bin/env bash
# run.sh — Entrypoint da zscan.
#
# Carrega configurações, valida pré-requisitos e inicia o pipeline.
# Normalmente executado pelo serviço systemd, mas pode ser chamado diretamente.
#
# Uso:
#   ./run.sh                    # usa configs/app.env
#   ./run.sh /caminho/app.env   # usa arquivo de config customizado

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${1:-"$SCRIPT_DIR/configs/app.env"}"
ENV_LOCAL="$SCRIPT_DIR/configs/app.env.local"

# ---------------------------------------------------------------------------
# Carrega configuração
# ---------------------------------------------------------------------------

if [[ ! -f "$ENV_FILE" ]]; then
    echo "[zscan] ERRO: arquivo de configuração não encontrado: $ENV_FILE" >&2
    exit 1
fi

# Carrega base
set -a
source "$ENV_FILE"
# Sobrescreve com local (configuração do operador, não versionada)
[[ -f "$ENV_LOCAL" ]] && source "$ENV_LOCAL"
set +a

# ---------------------------------------------------------------------------
# Validações de pré-requisito
# ---------------------------------------------------------------------------

fail() { echo "[zscan] ERRO: $*" >&2; exit 1; }
warn() { echo "[zscan] AVISO: $*"; }

# Dispositivo de vídeo
[[ -e "${VIDEO_DEVICE:-}" ]] || fail "VIDEO_DEVICE '${VIDEO_DEVICE:-}' não encontrado. Execute ./tools/detect_device.sh"

# ONNX (obrigatório — nvinfer compila o engine na 1ª execução)
ONNX_PATH="$SCRIPT_DIR/models/polyp.onnx"
[[ -f "$ONNX_PATH" ]] || fail "ONNX não encontrado: $ONNX_PATH. Execute: python3 DeepStream-Yolo/utils/export_yolov12.py -w <modelo.pt> -s 640"
ENGINE_PATH="$SCRIPT_DIR/${MODEL_ENGINE:-model_b1_gpu0_fp16.engine}"

# Python do venv local (contém pyds); fallback para python3 do sistema
PYTHON="$SCRIPT_DIR/venv/bin/python3"
[[ -x "$PYTHON" ]] || PYTHON=python3

# pyds (DeepStream Python bindings)
"$PYTHON" -c "import pyds" 2>/dev/null || fail "pyds não instalado. Execute: venv/bin/pip install pyds-*.whl"

# Parser customizado DeepStream-Yolo
PARSER_SO="${PARSER_SO:-$SCRIPT_DIR/DeepStream-Yolo/nvdsinfer_custom_impl_Yolo/libnvdsinfer_custom_impl_Yolo.so}"
[[ -f "$PARSER_SO" ]] || PARSER_SO="/opt/zscan/DeepStream-Yolo/libnvdsinfer_custom_impl_Yolo.so"
[[ -f "$PARSER_SO" ]] || fail "Parser YOLO não encontrado. Execute: cd DeepStream-Yolo && CUDA_VER=12.6 make -C nvdsinfer_custom_impl_Yolo"

# ---------------------------------------------------------------------------
# Exporta caminhos para o pipeline
# ---------------------------------------------------------------------------

export MODEL_ENGINE="$ENGINE_PATH"
export INFER_CONFIG="$SCRIPT_DIR/configs/infer_primary.txt"

# Ajusta infer_primary.txt para usar o engine path absoluto em tempo de execução
# (nvinfer não expande variáveis de ambiente no arquivo de config)
TMP_INFER_CONFIG=$(mktemp /tmp/zscan_infer_XXXXXX.txt)
trap 'rm -f "$TMP_INFER_CONFIG"' EXIT

ONNX_ABS_PATH="$SCRIPT_DIR/models/polyp.onnx"
LABELS_ABS_PATH="$SCRIPT_DIR/models/labels.txt"
sed "s|onnx-file=.*|onnx-file=$ONNX_ABS_PATH|g; \
     s|model-engine-file=.*|model-engine-file=$ENGINE_PATH|g; \
     s|custom-lib-path=.*|custom-lib-path=$PARSER_SO|g; \
     s|labelfile-path=.*|labelfile-path=$LABELS_ABS_PATH|g" \
    "$SCRIPT_DIR/configs/infer_primary.txt" > "$TMP_INFER_CONFIG"

export INFER_CONFIG="$TMP_INFER_CONFIG"

# ---------------------------------------------------------------------------
# Inicia o pipeline
# ---------------------------------------------------------------------------

echo "[zscan] Iniciando..."
echo "[zscan] VIDEO_DEVICE  : $VIDEO_DEVICE"
echo "[zscan] Resolução     : ${CAPTURE_WIDTH}x${CAPTURE_HEIGHT} @ ${CAPTURE_FPS}fps"
echo "[zscan] Engine        : $ENGINE_PATH"
echo "[zscan] Monitor limpo : display-id=${DISPLAY_CLEAN}"
echo "[zscan] Monitor infer : display-id=${DISPLAY_INFER}"
echo ""

cd "$SCRIPT_DIR"
exec "$PYTHON" src/pipeline.py
