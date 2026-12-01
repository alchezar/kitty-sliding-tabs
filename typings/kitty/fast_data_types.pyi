# Minimal stubs for the part of kitty used by tab_bar.py, taken from the
# kitty 0.51.1 sources. kitty's Python modules exist only inside kitty.

from collections.abc import Callable

from .boss import Boss
from .options.types import Options

GLFW_MOUSE_BUTTON_RIGHT: int
GLFW_PRESS: int

class Color:
    @property
    def as_sharp(self) -> str: ...
    def __int__(self) -> int: ...

class Region:
    left: int
    top: int
    right: int
    bottom: int
    width: int
    height: int

class Cursor:
    x: int
    y: int
    bg: int
    fg: int

class Line:
    # Indexing returns the text of a cell; kitty's own stub omits it.
    def __getitem__(self, x: int) -> str: ...
    def __len__(self) -> int: ...

class Screen:
    columns: int
    lines: int
    cursor: Cursor
    def line(self, num: int) -> Line: ...
    def draw(self, text: str) -> None: ...

def add_timer(callback: Callable[[int | None], None], interval: float, repeats: bool = True) -> int: ...
def get_boss() -> Boss: ...
def get_options() -> Options: ...
def mark_tab_bar_dirty(os_window_id: int, should_be_shown: bool) -> None: ...
def set_tab_bar_render_data(os_window_id: int, screen: Screen, left: int, top: int, right: int, bottom: int) -> None: ...
def viewport_for_window(os_window_id: int) -> tuple[Region, Region, int, int, int, int]: ...
