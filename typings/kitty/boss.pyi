# Minimal stubs for the part of kitty used by tab_bar.py, taken from the
# kitty 0.51.1 sources. kitty's Python modules exist only inside kitty.

from collections.abc import Callable

from .tabs import Tab, TabManager
from .window import Window

class Boss:
    os_window_map: dict[int, TabManager]
    def tab_for_id(self, tab_id: int) -> Tab | None: ...
    def mark_window_for_close(self, q: Window | int | None = None) -> None: ...
    def choose(
        self,
        msg: str,
        callback: Callable[[str], None],
        *choices: str,
        window: Window | None = None,
        default: str = "",
        title: str = "",
    ) -> Window | None: ...
