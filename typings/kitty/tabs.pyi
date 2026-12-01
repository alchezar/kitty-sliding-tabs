# Minimal stubs for the part of kitty used by tab_bar.py, taken from the
# kitty 0.51.1 sources. kitty's Python modules exist only inside kitty.

from .tab_bar import TabBar
from .window import Window

class Tab:
    id: int
    active_fg: int | None
    active_bg: int | None
    inactive_fg: int | None
    inactive_bg: int | None
    @property
    def effective_title(self) -> str: ...
    def mark_tab_bar_dirty(self) -> None: ...

class TabManager:
    tab_bar: TabBar
    tab_bar_hidden: bool
    @property
    def tab_bar_should_be_visible(self) -> bool: ...
    @property
    def active_window(self) -> Window | None: ...
    def update_tab_bar_data(self) -> None: ...
    def tab_for_id(self, tab_id: int) -> Tab | None: ...
    def handle_tab_bar_mouse(
        self, x: float, y: float, button: int, modifiers: int, action: int
    ) -> None: ...
