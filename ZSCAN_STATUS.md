# zscan — Status Técnico do MVP

**CEIA UFG × Zscan** | Março de 2026

---

## Stack Confirmada na Jetson

Levantamento realizado diretamente no hardware de produção:

| | |
|---|---|
| **Dispositivo** | Jetson Orin Nano Engineering Reference Developer Kit Super 8GB |
| **JetPack** | 6.2.1 — L4T 36.4.7|
| **DeepStream** | 7.1.0 (já instalado) |
| **TensorRT** | 10.3.0 |
| **CUDA** | 12.6 |
| **cuDNN** | 9.3 |
| **Python** | 3.10.12 |
| **Modo de energia** | MAXN\_SUPER (máximo) |
| **Swap** | 0 — **problema:** build TRT falha sem swap. Resolvido no `install.sh` |
| **Disco disponível** | 69 GB |
| **PyTorch / Ultralytics** | ❌ não instalados — entram via `install.sh` |

---

## Decisões Técnicas do Pipeline

### Formato de captura: NV12

A placa USB foi analisada via `v4l2-ctl`. Suporta **NV12 e YUY2** — MJPEG ausente. NV12 foi escolhido por ser o formato nativo do pipeline NVIDIA: ingerido diretamente pelo `nvstreammux` sem passar por `nvvideoconvert`, eliminando um estágio de processamento.

### Arquitetura do tee

O split do stream acontece **antes** do `nvstreammux`, não depois do `nvinfer`:

```
v4l2src (NV12) → capsfilter → tee
                                ├── queue (leaky=downstream) → nv3dsink          [Monitor limpo]
                                └── queue (leaky=downstream) → nvstreammux
                                                                    → nvinfer
                                                                    → nvvideoconvert
                                                                    → nvdsosd
                                                                    → nv3dsink   [Monitor inferência]
```

Consequência: o branch limpo tem **custo de GPU zero**. `leaky=downstream` em ambas as filas garante que frames antigos sejam descartados antes de causar acúmulo de buffer — crítico para latência em live source.

### INT8 descartado

TensorRT 10.x tem incompatibilidade conhecida com calibração INT8. FP16 permanece como único caminho viável neste stack — o que já era o plano.

### Parser YOLO

Utilizamos o **DeepStream-Yolo** (marcoslucianops) — referenciado diretamente na documentação oficial da Ultralytics para integração YOLO+DeepStream. Requer compilação de `.so` na Jetson via `make`, coberto pelo `install.sh`. O `cluster-mode=4` (NMS nativo do parser) foi escolhido em detrimento do `cluster-mode=2` do DeepStream por ser mais preciso para detecção de objetos pequenos como pólipos. Carlos já havia trabalhado com ele

### Resolução do colonoscópio

Sem acesso ao equipamento, usamos como baseline **1920×1080 @ 30fps** — padrão de mercado nos principais fabricantes (Olympus EVIS X1, Karl Storz Image 1 HD, Fujifilm). Totalmente configurável via `app.env.local`.

---

## O que está Implementado

Repositório de produção completo em `/prod_zscan`:

```
zscan/
├── install.sh              # Idempotente: swap, deps, pyds, DeepStream-Yolo, serviço
├── run.sh                  # Valida pré-requisitos, resolve paths absolutos, sobe pipeline
├── configs/
│   ├── app.env             # Defaults versionados
│   ├── infer_primary.txt   # nvinfer: engine FP16, custom-lib, cluster-mode, thresholds
│   └── labels.txt
├── src/
│   ├── pipeline.py         # Pipeline GStreamer completo (tee + dual sink)
│   └── callbacks.py        # Probe nvdsosd: cor/label dinâmicos via env
├── tools/
│   ├── detect_device.sh    # Lista /dev/video* com formatos e resoluções
│   └── export_engine.sh    # ONNX → engine FP16 via trtexec (shapes fixos 640×640)
└── systemd/zscan.service   # Restart=on-failure, aguarda display disponível
```

**Configuração por dispositivo** vai em `configs/app.env.local` (gitignored) — o operador não toca em código, só nesse arquivo.

---

## Como a Aplicação Roda em Produção

Não há binário empacotado nem container. A aplicação é um **serviço systemd** (`zscan.service`) que sobe automaticamente com o sistema operacional e gerencia o ciclo de vida do pipeline.

O que acontece do boot até a imagem no monitor:

1. A Jetson liga e o Ubuntu inicializa normalmente
2. O `zscan.service` é disparado automaticamente após o ambiente gráfico estar disponível
3. O serviço executa o `run.sh`, que valida os pré-requisitos (dispositivo de vídeo, engine, parser) e sobe o `pipeline.py`
4. O pipeline GStreamer/DeepStream inicializa, abre o dispositivo V4L2 e começa a consumir o stream do colonoscópio
5. Em menos de 10 segundos após o boot, os dois monitores já exibem vídeo

Em caso de falha — colonoscópio desconectado, erro de pipeline, queda de energia — o systemd reinicia o serviço automaticamente (`Restart=on-failure`, delay de 5s). **O operador não precisa intervir.**

Do ponto de vista do cliente, a operação é:

> Ligar o dispositivo → aguardar o boot → os monitores acendem com o vídeo.

Não há interface gráfica de controle, login, nem interação necessária. O único arquivo que um técnico precisa editar durante a instalação inicial é o `app.env.local` — resolução, dispositivo de vídeo e IDs dos monitores. Após isso, o dispositivo é autossuficiente.

Para replicar em uma nova unidade: clonar o repositório, rodar `sudo ./install.sh`, gerar o engine TRT com `export_engine.sh`, ajustar o `app.env.local`. O engine precisa ser gerado localmente em cada Jetson pois é compilado especificamente para aquele hardware pelo TensorRT.

---

## Dúvidas em Aberto

| # | Questão | Impacto técnico |
|---|---|---|
| 1 | **Resolução e FPS reais do colonoscópio** | Pode exigir ajuste do `capsfilter` e do `batched-push-timeout` no `nvstreammux` |
| 2 | **NV12 confirmado na placa em campo** | Se a placa não entregar NV12 naquele dispositivo específico, fallback para YUY2 + `nvvideoconvert` |
| 3 | **Display IDs dos dois monitores na Jetson** | Depende de como o kernel reconhece o adaptador — ajuste trivial em `app.env.local` |
| 4 | **Nome do arquivo do `.onnx`** e shapes de saída do modelo | O `export_engine.sh` usa `--minShapes=images:1x3x640x640` — confirmar que o modelo foi exportado com `imgsz=640` |
| 5 | **Processo de replicação** | Quem executa o `install.sh` e o `export_engine.sh` nos dispositivos vendidos |

---

## Próximos Passos

### Antes do teste presencial (Jetson em lab)

- [ ] Exportar `.onnx` na máquina de treino: `yolo export model=polyp.pt format=onnx imgsz=640 simplify=True`
- [ ] Transferir `.onnx` para `models/` na Jetson
- [ ] Rodar `sudo ./install.sh` — compila parser, configura swap, registra serviço
- [ ] Rodar `./tools/export_engine.sh models/polyp.onnx` — build do engine (~10–20min na primeira vez)
- [ ] Validar pipeline com fonte substituta (arquivo de vídeo de colonoscopia existente ou câmera USB qualquer) ajustando `VIDEO_DEVICE` e `VIDEO_FORMAT` em `app.env.local`
- [ ] Medir FPS em produção e confirmar ≥ 25fps

### No teste presencial (empresa Zscan)

- [ ] `./tools/detect_device.sh` para confirmar `/dev/video*` e formatos da placa com o colonoscópio conectado
- [ ] Verificar resolução e FPS reais: `v4l2-ctl --device=/dev/video0 --list-formats-ext`
- [ ] Ajustar `app.env.local` conforme necessário
- [ ] Validar split nos dois monitores e ausência de latência perceptível no feed limpo
- [ ] Validar qualidade das detecções com o profissional de saúde presente

---

## Riscos

| Risco | Prob. | Mitigação |
|---|---|---|
| Placa não entrega NV12 no campo | Baixa | Fallback: `VIDEO_FORMAT=YUY2` + `nvvideoconvert` no pipeline |
| FPS < 25 por gargalo no bus USB | Média | Testar com 720p antes de 1080p; USB 3.0 obrigatório |
| Engine incompatível entre Jetsons de lotes diferentes | Confirmada | Documentado: `export_engine.sh` deve rodar em cada dispositivo individualmente |
| `pyds` wheel não compatível com DS 7.1.0 exato | Baixa | `install.sh` compila do fonte como fallback automático |
| Display não disponível no boot antes do serviço | Média | `After=graphical.target` + `DISPLAY=:0` no service; pode precisar de ajuste para Wayland |

---

*CEIA UFG — equipe zscan*
