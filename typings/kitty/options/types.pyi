# Minimal stubs for the part of kitty used by tab_bar.py, taken from the
# kitty 0.51.1 sources. kitty's Python modules exist only inside kitty.

from ..fast_data_types import Color

class Options:
    active_tab_background: Color
    custom_shaders: tuple[str, ...]
