# Minimal stubs for the part of kitty used by tab_bar.py, taken from the
# kitty 0.51.1 sources. kitty's Python modules exist only inside kitty.

from .tabs import TabManager

class Boss:
    os_window_map: dict[int, TabManager]
