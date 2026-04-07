"""
callbacks.py — Probes GStreamer para processar metadados de inferência do DeepStream.
"""

import time
import pyds


# ---------------------------------------------------------------------------
# FPS tracker compartilhado entre os dois probes
# ---------------------------------------------------------------------------

class _FpsTracker:
    """Conta FPS de entrada (captura) e saída (pipeline completo)."""

    def __init__(self, window: float = 1.0):
        self._window = window
        self._input_times: list[float] = []
        self._output_times: list[float] = []

    def tick_input(self) -> None:
        now = time.monotonic()
        self._input_times.append(now)
        self._input_times = [t for t in self._input_times if now - t <= self._window]

    def tick_output(self) -> None:
        now = time.monotonic()
        self._output_times.append(now)
        self._output_times = [t for t in self._output_times if now - t <= self._window]

    @property
    def input_fps(self) -> float:
        return len(self._input_times) / self._window

    @property
    def output_fps(self) -> float:
        return len(self._output_times) / self._window


fps = _FpsTracker()


# ---------------------------------------------------------------------------
# Helpers de cor
# ---------------------------------------------------------------------------

def _get_env_color() -> tuple[int, int, int, int]:
    import os
    r = int(os.environ.get("BBOX_COLOR_R", 0))
    g = int(os.environ.get("BBOX_COLOR_G", 255))
    b = int(os.environ.get("BBOX_COLOR_B", 0))
    a = int(os.environ.get("BBOX_COLOR_A", 255))
    return r, g, b, a


# ---------------------------------------------------------------------------
# Probe de entrada: conta frames da placa de captura
# ---------------------------------------------------------------------------

def source_pad_probe(pad, info, _user_data):
    """Probe no pad de saída do capsfilter-src. Conta FPS de entrada."""
    import gi
    gi.require_version("Gst", "1.0")
    from gi.repository import Gst

    if info.get_buffer():
        fps.tick_input()
    return Gst.PadProbeReturn.OK


# ---------------------------------------------------------------------------
# Probe de saída: processa detecções e exibe overlay de FPS
# ---------------------------------------------------------------------------

def osd_sink_pad_buffer_probe(pad, info, _user_data):
    """
    Probe no sink pad do nvdsosd.
    - Aplica cor e rótulo nas bounding boxes
    - Exibe overlay de FPS (entrada e saída) no canto superior esquerdo
    """
    import gi
    gi.require_version("Gst", "1.0")
    from gi.repository import Gst

    gst_buffer = info.get_buffer()
    if not gst_buffer:
        return Gst.PadProbeReturn.OK

    batch_meta = pyds.gst_buffer_get_nvds_batch_meta(hash(gst_buffer))
    if not batch_meta:
        return Gst.PadProbeReturn.OK

    fps.tick_output()
    bbox_r, bbox_g, bbox_b, bbox_a = _get_env_color()

    frame_list = batch_meta.frame_meta_list
    while frame_list is not None:
        try:
            frame_meta = pyds.NvDsFrameMeta.cast(frame_list.data)
        except StopIteration:
            break

        # --- Bounding boxes ---
        obj_list = frame_meta.obj_meta_list
        while obj_list is not None:
            try:
                obj_meta = pyds.NvDsObjectMeta.cast(obj_list.data)
            except StopIteration:
                break

            obj_meta.rect_params.border_color.set(
                bbox_r / 255.0,
                bbox_g / 255.0,
                bbox_b / 255.0,
                bbox_a / 255.0,
            )
            obj_meta.rect_params.border_width = 3
            obj_meta.rect_params.has_bg_color = 0

            confidence_pct = int(obj_meta.confidence * 100)
            obj_meta.text_params.display_text = f"polyp {confidence_pct}%"
            obj_meta.text_params.font_params.font_size = 14
            obj_meta.text_params.set_bg_clr = 1
            obj_meta.text_params.text_bg_clr.set(0.0, 0.0, 0.0, 0.6)

            try:
                obj_list = obj_list.next
            except StopIteration:
                break

        # --- Overlay de FPS ---
        display_meta = pyds.nvds_acquire_display_meta_from_pool(batch_meta)
        display_meta.num_labels = 1
        tp = display_meta.text_params[0]
        tp.display_text = f"In: {fps.input_fps:.1f} fps  |  Out: {fps.output_fps:.1f} fps"
        tp.x_offset = 10
        tp.y_offset = 10
        tp.font_params.font_name = "Serif"
        tp.font_params.font_size = 14
        tp.font_params.font_color.set(1.0, 1.0, 1.0, 1.0)
        tp.set_bg_clr = 1
        tp.text_bg_clr.set(0.0, 0.0, 0.0, 0.6)
        pyds.nvds_add_display_meta_to_frame(frame_meta, display_meta)

        try:
            frame_list = frame_list.next
        except StopIteration:
            break

    return Gst.PadProbeReturn.OK
