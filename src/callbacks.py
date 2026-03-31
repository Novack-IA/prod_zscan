"""
callbacks.py — Probes GStreamer para processar metadados de inferência do DeepStream.

A probe é anexada ao pad de sink do nvdsosd. Ela lê os metadados de objeto
detectados pelo nvinfer e aplica a cor de bounding box configurada via app.env.
"""

import pyds


def _get_env_color() -> tuple[int, int, int, int]:
    import os
    r = int(os.environ.get("BBOX_COLOR_R", 0))
    g = int(os.environ.get("BBOX_COLOR_G", 255))
    b = int(os.environ.get("BBOX_COLOR_B", 0))
    a = int(os.environ.get("BBOX_COLOR_A", 255))
    return r, g, b, a


def osd_sink_pad_buffer_probe(pad, info, _user_data):
    """
    Probe no sink pad do nvdsosd.

    Itera sobre cada frame no batch e sobre cada objeto detectado,
    configurando a cor de exibição da bounding box conforme app.env.
    Retorna Gst.PadProbeReturn.OK para não interromper o pipeline.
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

    bbox_r, bbox_g, bbox_b, bbox_a = _get_env_color()

    frame_list = batch_meta.frame_meta_list
    while frame_list is not None:
        try:
            frame_meta = pyds.NvDsFrameMeta.cast(frame_list.data)
        except StopIteration:
            break

        obj_list = frame_meta.obj_meta_list
        while obj_list is not None:
            try:
                obj_meta = pyds.NvDsObjectMeta.cast(obj_list.data)
            except StopIteration:
                break

            # Aplica cor da bounding box
            obj_meta.rect_params.border_color.set(
                bbox_r / 255.0,
                bbox_g / 255.0,
                bbox_b / 255.0,
                bbox_a / 255.0,
            )
            obj_meta.rect_params.border_width = 3
            obj_meta.rect_params.has_bg_color = 0

            # Rótulo: "polyp XX%"
            confidence_pct = int(obj_meta.confidence * 100)
            obj_meta.text_params.display_text = f"polyp {confidence_pct}%"
            obj_meta.text_params.font_params.font_size = 14
            obj_meta.text_params.set_bg_clr = 1
            obj_meta.text_params.text_bg_clr.set(0.0, 0.0, 0.0, 0.6)

            try:
                obj_list = obj_list.next
            except StopIteration:
                break

        try:
            frame_list = frame_list.next
        except StopIteration:
            break

    return Gst.PadProbeReturn.OK
