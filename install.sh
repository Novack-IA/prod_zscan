#!/usr/bin/env bash
# install.sh — Setup completo da zscan na Jetson Orin Nano.
#
# Executa como root (ou com sudo). Idempotente: pode ser rodado novamente
# sem quebrar uma instalação existente.
#
# Passos realizados:
#   1. Swap (necessário para build TRT)
#   2. Dependências do sistema (v4l-utils, python3-gi, etc.)
#   3. DeepStream Python bindings (pyds)
#   4. DeepStream-Yolo (parser customizado YOLO + compilação)
#   5. Permissões de vídeo para o usuário
#   6. Serviço systemd zscan
#
# Uso:
#   sudo ./install.sh

set -euo pipefail

# ---------------------------------------------------------------------------
# Configurações
# ---------------------------------------------------------------------------

ZSCAN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="/opt/zscan"
ZSCAN_USER="${SUDO_USER:-$(whoami)}"
DEEPSTREAM_PYTHON_VER="v1.1.11"   # compatível com DeepStream 7.1 / Python 3.10
DEEPSTREAM_YOLO_DIR="${INSTALL_DIR}/DeepStream-Yolo"
SWAP_FILE="/swapfile"
SWAP_SIZE_GB=8

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

info()  { echo -e "\n\033[1;32m[zscan]\033[0m $*"; }
warn()  { echo -e "\n\033[1;33m[zscan WARN]\033[0m $*"; }
error() { echo -e "\n\033[1;31m[zscan ERRO]\033[0m $*" >&2; exit 1; }

require_root() {
    [[ "$EUID" -eq 0 ]] || error "Execute como root: sudo ./install.sh"
}

# ---------------------------------------------------------------------------
# 1. Swap
# ---------------------------------------------------------------------------

setup_swap() {
    info "Configurando swap (${SWAP_SIZE_GB}GB)..."

    if swapon --show | grep -q "$SWAP_FILE"; then
        info "Swap já ativo em $SWAP_FILE. Pulando."
        return
    fi

    if [[ ! -f "$SWAP_FILE" ]]; then
        fallocate -l "${SWAP_SIZE_GB}G" "$SWAP_FILE"
        chmod 600 "$SWAP_FILE"
        mkswap "$SWAP_FILE"
    fi

    swapon "$SWAP_FILE"

    # Persistência no fstab
    if ! grep -q "$SWAP_FILE" /etc/fstab; then
        echo "$SWAP_FILE none swap sw 0 0" >> /etc/fstab
    fi

    info "Swap configurado: $(swapon --show)"
}

# ---------------------------------------------------------------------------
# 2. Dependências do sistema
# ---------------------------------------------------------------------------

install_system_deps() {
    info "Atualizando pacotes e instalando dependências..."

    apt-get update -qq
    apt-get install -y --no-install-recommends \
        python3-pip \
        python3-dev \
        python3-gi \
        python3-gi-cairo \
        gir1.2-gstreamer-1.0 \
        gstreamer1.0-tools \
        gstreamer1.0-plugins-good \
        gstreamer1.0-plugins-bad \
        v4l-utils \
        git \
        cmake \
        build-essential \
        pkg-config \
        libgstreamer1.0-dev \
        libgstreamer-plugins-base1.0-dev

    info "Dependências do sistema instaladas."
}

# ---------------------------------------------------------------------------
# 3. DeepStream Python bindings (pyds)
# ---------------------------------------------------------------------------

install_pyds() {
    info "Instalando DeepStream Python bindings (pyds)..."

    if python3 -c "import pyds" &>/dev/null; then
        info "pyds já instalado. Pulando."
        return
    fi

    PYDS_DIR=$(mktemp -d)
    git clone --depth 1 --branch "$DEEPSTREAM_PYTHON_VER" \
        https://github.com/NVIDIA-AI-IOT/deepstream_python_apps.git \
        "$PYDS_DIR"

    # O wheel pré-compilado para DS 7.1 / Python 3.10 / aarch64
    WHEEL=$(find "$PYDS_DIR/bindings/dist" -name "pyds-*.whl" 2>/dev/null | head -1 || true)

    if [[ -n "$WHEEL" ]]; then
        pip3 install "$WHEEL"
    else
        # Compila do fonte se não houver wheel
        info "Compilando pyds do fonte (pode demorar)..."
        cd "$PYDS_DIR/bindings"
        mkdir -p build && cd build
        cmake .. -DPYTHON_MAJOR_VERSION=3 -DPYTHON_MINOR_VERSION=10
        make -j"$(nproc)"
        pip3 install ../dist/*.whl
    fi

    rm -rf "$PYDS_DIR"
    info "pyds instalado."
}

# ---------------------------------------------------------------------------
# 4. DeepStream-Yolo (parser customizado)
# ---------------------------------------------------------------------------

install_deepstream_yolo() {
    info "Instalando DeepStream-Yolo (parser YOLO customizado)..."

    mkdir -p "$INSTALL_DIR"

    if [[ -d "$DEEPSTREAM_YOLO_DIR" ]]; then
        info "DeepStream-Yolo já presente. Atualizando..."
        git -C "$DEEPSTREAM_YOLO_DIR" pull --ff-only || warn "Não foi possível atualizar — usando versão existente."
    else
        git clone --depth 1 \
            https://github.com/marcoslucianops/DeepStream-Yolo.git \
            "$DEEPSTREAM_YOLO_DIR"
    fi

    info "Compilando parser YOLO customizado..."
    cd "$DEEPSTREAM_YOLO_DIR"
    CUDA_VER=12.6 make -C nvdsinfer_custom_impl_Yolo -j"$(nproc)"

    info "DeepStream-Yolo compilado: $(ls "$DEEPSTREAM_YOLO_DIR"/libnvdsinfer_custom_impl_Yolo.so)"
}

# ---------------------------------------------------------------------------
# 5. Instala arquivos do repositório em /opt/zscan
# ---------------------------------------------------------------------------

install_repo() {
    info "Instalando repositório em $INSTALL_DIR..."

    mkdir -p "$INSTALL_DIR"

    # Copia repositório (exceto .git)
    rsync -a --exclude='.git' "$ZSCAN_DIR/" "$INSTALL_DIR/"

    # Cria app.env.local se não existir (não sobrescreve configurações do operador)
    if [[ ! -f "$INSTALL_DIR/configs/app.env.local" ]]; then
        cp "$INSTALL_DIR/configs/app.env" "$INSTALL_DIR/configs/app.env.local"
        info "Criado configs/app.env.local — edite este arquivo para configurar o dispositivo."
    fi

    chown -R "$ZSCAN_USER":"$ZSCAN_USER" "$INSTALL_DIR"
    chmod +x "$INSTALL_DIR/run.sh" \
             "$INSTALL_DIR/tools/detect_device.sh" \
             "$INSTALL_DIR/tools/export_engine.sh"

    info "Repositório instalado em $INSTALL_DIR."
}

# ---------------------------------------------------------------------------
# 6. Permissões de vídeo
# ---------------------------------------------------------------------------

setup_video_permissions() {
    info "Adicionando $ZSCAN_USER ao grupo 'video'..."
    usermod -aG video "$ZSCAN_USER" || warn "Não foi possível adicionar ao grupo video."
    info "Permissão de vídeo configurada (efetiva no próximo login)."
}

# ---------------------------------------------------------------------------
# 7. Serviço systemd
# ---------------------------------------------------------------------------

install_systemd_service() {
    info "Instalando serviço systemd zscan..."

    SERVICE_SRC="$INSTALL_DIR/systemd/zscan.service"
    SERVICE_DST="/etc/systemd/system/zscan.service"

    # Substitui placeholder de usuário no service file
    sed "s|__ZSCAN_USER__|$ZSCAN_USER|g; s|__INSTALL_DIR__|$INSTALL_DIR|g" \
        "$SERVICE_SRC" > "$SERVICE_DST"

    systemctl daemon-reload
    systemctl enable zscan.service

    info "Serviço zscan habilitado (inicia no próximo boot)."
    info "Para iniciar agora: sudo systemctl start zscan"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

main() {
    require_root

    info "=============================="
    info " zscan — Instalação"
    info " Usuário: $ZSCAN_USER"
    info " Destino: $INSTALL_DIR"
    info "=============================="

    setup_swap
    install_system_deps
    install_pyds
    install_deepstream_yolo
    install_repo
    setup_video_permissions
    install_systemd_service

    info "=============================="
    info " Instalação concluída!"
    info "=============================="
    echo ""
    echo "Próximos passos:"
    echo "  1. Edite $INSTALL_DIR/configs/app.env.local"
    echo "     - Defina VIDEO_DEVICE (use ./tools/detect_device.sh)"
    echo "     - Confirme CAPTURE_WIDTH / CAPTURE_HEIGHT / CAPTURE_FPS"
    echo "  2. Coloque o engine TRT em $INSTALL_DIR/models/polyp.engine"
    echo "     (ou gere via ./tools/export_engine.sh models/polyp.onnx)"
    echo "  3. Inicie: sudo systemctl start zscan"
    echo "     Logs:    sudo journalctl -u zscan -f"
    echo ""
}

main "$@"
