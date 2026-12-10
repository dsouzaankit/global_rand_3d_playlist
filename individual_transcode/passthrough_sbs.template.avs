# Passthrough fallback AVS (fisheye pass-2 / hybrid flat / context menu): read source only, no 2D->3D.
# Used when the StreamTo3D GUI template is missing, the clip is already full SBS, or -PassthroughOnly.
# Mono -> duplicate to full SBS for Skybox; already-wide SBS -> pass through.
# Do not pass fps=/convertfps to DirectShow — the graph FRC blends and looks soft.
SetFilterMTMode("DEFAULT_MT_MODE", 2)
StreamTo3D_fps_num=30000
StreamTo3D_fps_den=1001
clip = DirectShowSource("StreamTo3D_input.mp4")
clip = AssumeFPS(clip, StreamTo3D_fps_num, StreamTo3D_fps_den)
w = width(clip)
h = height(clip)
clip = (w < h * 2 - 8) ? StackHorizontal(clip, clip) : clip
clip
