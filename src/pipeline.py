"""
pipeline.py — Pipeline principal zscan (DeepStream 7.1 + GStreamer).

Arquitetura:
    v4l2src (NV12)
      └─ tee
           ├─ queue ─ nv3dsink                          [Monitor limpo]
           └─ queue ─ nvstreammux ─ nvinfer ─ nvvideoconvert ─ nvdsosd ─ nv3dsink  [Monitor inferência]

Uso:
    python3 src/pipeline.py
    (normalmente invocado via run.sh)
"""

import os
import sys
import signal

import gi
gi.require_version("Gst", "1.0")
gi.require_version("GLib", "2.0")
from gi.repository import Gst, GLib

from callbacks import osd_sink_pad_buffer_probe

# ---------------------------------------------------------------------------
# Helpers de configuração
# ---------------------------------------------------------------------------

def _env(key: str, default: str) -> str:
    return os.environ.get(key, default)


def _int_env(key: str, default: int) -> int:
    return int(os.environ.get(key, default))


def _make(element_type: str, name: str) -> Gst.Element:
    el = Gst.ElementFactory.make(element_type, name)
    if not el:
        raise RuntimeError(f"Falha ao criar elemento GStreamer: {element_type} ({name})")
    return el


# ---------------------------------------------------------------------------
# Construção do pipeline
# ---------------------------------------------------------------------------

def build_pipeline() -> Gst.Pipeline:
    video_device  = _env("VIDEO_DEVICE",  "/dev/video0")
    video_format  = _env("VIDEO_FORMAT",  "NV12")
    width         = _int_env("CAPTURE_WIDTH",  1920)
    height        = _int_env("CAPTURE_HEIGHT", 1080)
    fps           = _int_env("CAPTURE_FPS",    30)
    engine_path   = _env("MODEL_ENGINE",  "models/polyp.engine")
    infer_config  = _env("INFER_CONFIG",  "configs/infer_primary.txt")
    display_clean = _int_env("DISPLAY_CLEAN", 0)
    display_infer = _int_env("DISPLAY_INFER", 1)

    pipeline = Gst.Pipeline.new("zscan-pipeline")

    # --- Source ---
    source = _make("v4l2src", "source")
    source.set_property("device", video_device)

    caps_src = Gst.Caps.from_string(
        f"video/x-raw,format={video_format},"
        f"width={width},height={height},"
        f"framerate={fps}/1"
    )
    capsfilter_src = _make("capsfilter", "capsfilter-src")
    capsfilter_src.set_property("caps", caps_src)

    # --- Tee: divide o stream bruto ---
    tee = _make("tee", "raw-tee")

    # --- Branch LIMPO (sem inferência) ---
    queue_clean = _make("queue", "queue-clean")
    queue_clean.set_property("max-size-buffers", 4)
    queue_clean.set_property("leaky", 2)  # leaky=downstream: descarta frames antigos

    sink_clean = _make("nv3dsink", "sink-clean")
    sink_clean.set_property("sync", False)
    sink_clean.set_property("display-id", display_clean)

    # --- Branch INFERÊNCIA ---
    queue_infer = _make("queue", "queue-infer")
    queue_infer.set_property("max-size-buffers", 4)
    queue_infer.set_property("leaky", 2)

    streammux = _make("nvstreammux", "streammux")
    streammux.set_property("batch-size", 1)
    streammux.set_property("width", width)
    streammux.set_property("height", height)
    # batched-push-timeout em microsegundos (1/fps * 1e6 * 0.9 de margem)
    streammux.set_property("batched-push-timeout", int(1_000_000 / fps * 0.9))
    streammux.set_property("live-source", True)

    nvinfer = _make("nvinfer", "primary-inference")
    nvinfer.set_property("config-file-path", infer_config)

    nvvidconv = _make("nvvideoconvert", "nvvidconv")

    nvosd = _make("nvdsosd", "onscreen-display")
    nvosd.set_property("process-mode", 0)  # 0=CPU, 1=GPU — CPU é suficiente para 1 stream
    nvosd.set_property("display-text", True)

    sink_infer = _make("nv3dsink", "sink-infer")
    sink_infer.set_property("sync", False)
    sink_infer.set_property("display-id", display_infer)

    # --- Adiciona todos ao pipeline ---
    for el in [
        source, capsfilter_src, tee,
        queue_clean, sink_clean,
        queue_infer, streammux, nvinfer, nvvidconv, nvosd, sink_infer,
    ]:
        pipeline.add(el)

    # --- Linkagem: source → capsfilter → tee ---
    if not source.link(capsfilter_src):
        raise RuntimeError("Falha ao linkar source → capsfilter")
    if not capsfilter_src.link(tee):
        raise RuntimeError("Falha ao linkar capsfilter → tee")

    # --- Branch limpo: tee → queue_clean → sink_clean ---
    tee_src_clean = tee.get_request_pad("src_%u")
    queue_clean_sink = queue_clean.get_static_pad("sink")
    if tee_src_clean.link(queue_clean_sink) != Gst.PadLinkReturn.OK:
        raise RuntimeError("Falha ao linkar tee → queue_clean")
    if not queue_clean.link(sink_clean):
        raise RuntimeError("Falha ao linkar queue_clean → sink_clean")

    # --- Branch inferência: tee → queue_infer → streammux → nvinfer → nvvidconv → nvosd → sink_infer ---
    tee_src_infer = tee.get_request_pad("src_%u")
    queue_infer_sink = queue_infer.get_static_pad("sink")
    if tee_src_infer.link(queue_infer_sink) != Gst.PadLinkReturn.OK:
        raise RuntimeError("Falha ao linkar tee → queue_infer")

    # queue_infer → streammux.sink_0
    mux_sink = streammux.get_request_pad("sink_0")
    queue_infer_src = queue_infer.get_static_pad("src")
    if queue_infer_src.link(mux_sink) != Gst.PadLinkReturn.OK:
        raise RuntimeError("Falha ao linkar queue_infer → streammux.sink_0")

    if not streammux.link(nvinfer):
        raise RuntimeError("Falha ao linkar streammux → nvinfer")
    if not nvinfer.link(nvvidconv):
        raise RuntimeError("Falha ao linkar nvinfer → nvvidconv")
    if not nvvidconv.link(nvosd):
        raise RuntimeError("Falha ao linkar nvvidconv → nvosd")
    if not nvosd.link(sink_infer):
        raise RuntimeError("Falha ao linkar nvosd → sink_infer")

    # --- Probe no sink pad do nvosd para customizar bounding boxes ---
    osd_sink_pad = nvosd.get_static_pad("sink")
    if not osd_sink_pad:
        raise RuntimeError("Não foi possível obter o sink pad do nvdsosd")
    osd_sink_pad.add_probe(Gst.PadProbeType.BUFFER, osd_sink_pad_buffer_probe, 0)

    return pipeline


# ---------------------------------------------------------------------------
# Loop principal
# ---------------------------------------------------------------------------

def main() -> None:
    Gst.init(None)

    print("[zscan] Construindo pipeline...")
    try:
        pipeline = build_pipeline()
    except RuntimeError as e:
        print(f"[zscan] ERRO ao construir pipeline: {e}", file=sys.stderr)
        sys.exit(1)

    loop = GLib.MainLoop()

    def on_message(bus, message, _loop):
        t = message.type
        if t == Gst.MessageType.EOS:
            print("[zscan] Fim do stream (EOS).")
            _loop.quit()
        elif t == Gst.MessageType.ERROR:
            err, debug = message.parse_error()
            print(f"[zscan] ERRO no pipeline: {err} | debug: {debug}", file=sys.stderr)
            _loop.quit()

    bus = pipeline.get_bus()
    bus.add_signal_watch()
    bus.connect("message", on_message, loop)

    def on_sigint(_sig, _frame):
        print("\n[zscan] Interrompido pelo usuário.")
        loop.quit()

    signal.signal(signal.SIGINT, on_sigint)
    signal.signal(signal.SIGTERM, on_sigint)

    print("[zscan] Iniciando pipeline...")
    ret = pipeline.set_state(Gst.State.PLAYING)
    if ret == Gst.StateChangeReturn.FAILURE:
        print("[zscan] ERRO: pipeline não entrou em PLAYING.", file=sys.stderr)
        sys.exit(1)

    print("[zscan] Pipeline rodando. Ctrl+C para encerrar.")
    loop.run()

    print("[zscan] Encerrando pipeline...")
    pipeline.set_state(Gst.State.NULL)
    print("[zscan] Encerrado.")


if __name__ == "__main__":
    main()
