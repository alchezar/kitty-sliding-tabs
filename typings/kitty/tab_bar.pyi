# Minimal stubs for the part of kitty used by tab_bar.py, taken from the
# kitty 0.51.1 sources. kitty's Python modules exist only inside kitty.

from collections.abc import Callable, Sequence
from typing import NamedTuple

from .fast_data_types import Color, Region, Screen
from .types import WindowGeometry

class TabBarData(NamedTuple):
    title: str
    is_active: bool = False
    needs_attention: bool = False
    tab_id: int = -1
    os_window_id: int = 0
    num_windows: int = 0
    num_window_groups: int = 0
    layout_name: str = ""
    has_activity_since_last_focus: bool = False
    active_fg: int | None = None
    active_bg: int | None = None
    inactive_fg: int | None = None
    inactive_bg: int | None = None

class DrawData(NamedTuple):
    leading_spaces: int
    sep: str
    trailing_spaces: int
    bell_on_tab: str
    alpha: Sequence[float]
    active_fg: Color
    active_bg: Color
    inactive_fg: Color
    inactive_bg: Color
    default_bg: Color
    title_template: str
    active_title_template: str | None
    def tab_fg(self, tab: TabBarData) -> int: ...
    def tab_bg(self, tab: TabBarData) -> int: ...

class ExtraData:
    prev_tab: TabBarData | None
    next_tab: TabBarData | None
    for_layout: bool

class CellRange(NamedTuple):
    start: int
    end: int

class TabExtent(NamedTuple):
    tab_id: int
    x: CellRange
    y: CellRange

DrawTabFunc = Callable[
    [DrawData, Screen, TabBarData, int, int, int, bool, ExtraData], int
]

class TabBar:
    os_window_id: int
    screen: Screen
    draw_func: DrawTabFunc
    draw_data: DrawData
    tab_extents: Sequence[TabExtent]
    window_geometry: WindowGeometry
    margin_width: int
    is_vertical: bool
    laid_out_once: bool
    _last_viewport: tuple[Region, Region, int, int] | None
    def layout(self) -> None: ...
    def tab_id_at(self, x: int, y: int) -> int: ...
    def update_blank_rects(
        self, central: Region, tab_bar: Region, vw: int, vh: int
    ) -> None: ...
    def update_horizontal(self, data: Sequence[TabBarData]) -> bool: ...

def as_rgb(x: int) -> int: ...
def draw_tab_with_separator(
    draw_data: DrawData,
    screen: Screen,
    tab: TabBarData,
    before: int,
    max_tab_length: int,
    index: int,
    is_last: bool,
    extra_data: ExtraData,
) -> int: ...
