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

# Engine TRT
ENGINE_PATH="$SCRIPT_DIR/${MODEL_ENGINE:-models/polyp.engine}"
[[ -f "$ENGINE_PATH" ]] || fail "Engine não encontrado: $ENGINE_PATH. Execute ./tools/export_engine.sh"

# pyds (DeepStream Python bindings)
python3 -c "import pyds" 2>/dev/null || fail "pyds não instalado. Execute sudo ./install.sh"

# Parser customizado DeepStream-Yolo
PARSER_SO="/opt/zscan/DeepStream-Yolo/libnvdsinfer_custom_impl_Yolo.so"
[[ -f "$PARSER_SO" ]] || fail "Parser YOLO não encontrado: $PARSER_SO. Execute sudo ./install.sh"

# ---------------------------------------------------------------------------
# Exporta caminhos para o pipeline
# ---------------------------------------------------------------------------

export MODEL_ENGINE="$ENGINE_PATH"
export INFER_CONFIG="$SCRIPT_DIR/configs/infer_primary.txt"

# Ajusta infer_primary.txt para usar o engine path absoluto em tempo de execução
# (nvinfer não expande variáveis de ambiente no arquivo de config)
TMP_INFER_CONFIG=$(mktemp /tmp/zscan_infer_XXXXXX.txt)
trap 'rm -f "$TMP_INFER_CONFIG"' EXIT

sed "s|model-engine-file=.*|model-engine-file=$ENGINE_PATH|g; \
     s|custom-lib-path=.*|custom-lib-path=$PARSER_SO|g" \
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
exec python3 src/pipeline.py
