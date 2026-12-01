"""Draw numbered Kitty tabs with a sliding rounded highlight."""

import re
import time
from collections.abc import Callable, Sequence
from pathlib import Path
from typing import NamedTuple, cast

from kitty.fast_data_types import (
    GLFW_MOUSE_BUTTON_RIGHT,
    GLFW_PRESS,
    Screen,
    add_timer,
    get_boss,
    get_options,
    mark_tab_bar_dirty,
    set_tab_bar_render_data,
    viewport_for_window,
)
from kitty.tab_bar import (
    DrawData,
    ExtraData,
    TabBar,
    TabBarData,
    as_rgb,
    draw_tab_with_separator,
)
from kitty.tabs import Tab, TabManager
from kitty.window import Window


def draw_tab(
    draw_data: DrawData,
    screen: Screen,
    tab: TabBarData,
    before: int,
    max_tab_length: int,
    index: int,
    is_last: bool,
    extra_data: ExtraData,
) -> int:
    if not tab.is_active or max_tab_length < 4:
        return draw_tab_with_separator(
            draw_data, screen, tab, before, max_tab_length, index, is_last, extra_data
        )

    template = draw_data.active_title_template or draw_data.title_template
    padded = draw_data._replace(
        active_title_template=template.strip(), leading_spaces=1, trailing_spaces=1
    )
    return draw_tab_with_separator(
        padded, screen, tab, before, max_tab_length, index, is_last, extra_data
    )


# Kitty normally splits the unused fraction of a character cell between both
# edges. Leave those spare pixels on the right so the configured left margin
# remains equal to the top margin at every window width.
#
# The markers below are function attributes: kitty wraps draw_tab with
# functools.wraps, which copies them, and a reloaded tab_bar.py finds the
# original methods through them instead of wrapping its own patches.
native_layout = cast(
    Callable[[TabBar], None], getattr(TabBar.layout, "_native_layout", TabBar.layout)
)
vars(draw_tab)["_equal_margins"] = True


def layout(self: TabBar) -> None:
    native_layout(self)
    if (
        not getattr(self.draw_func, "_equal_margins", False)
        or self.is_vertical
        or not self.laid_out_once
        or self._last_viewport is None
    ):
        return
    geometry = self.window_geometry
    offset = geometry.left - self.margin_width
    if offset <= 0:
        return
    geometry = geometry._replace(
        left=geometry.left - offset, right=geometry.right - offset
    )
    self.window_geometry = geometry
    self.update_blank_rects(*self._last_viewport)
    set_tab_bar_render_data(self.os_window_id, self.screen, *geometry[:4])


vars(layout)["_native_layout"] = native_layout
TabBar.layout = layout


SLIDE_SECONDS = 0.180
# The record the shader reads from the last blank cells of the bar, left to
# right:
# - the title colors of the inactive tabs, then the inactive index, active
#   title, active index, starting highlight, target highlight and the active
#   tab's inactive title colors, each cell painted in that color;
# - fade progress and the number of inactive title colors (control_value),
#   current highlight left/right, target left/right, grid left edge, row
#   height and cell width in pixels, each encoded by slide_marker_color.
# The shader finds the record by scanning in from the right edge for the
# cell-width cell, so nothing about the font size, display scale, margins or
# colors is hardcoded on either side.
RECORD_SIGNATURE = (2, 1, 2, 3, 2, 2, 1, 3)
MAX_TITLE_COLORS = 15
# The index color of a title template, as in {fmt.fg._9399b2}{index}.
INDEX_COLOR = re.compile(r"\{fmt\.fg\._([0-9a-fA-F]{6})\}\s*\{index\}")

# The editor color theme the right-click menu takes its colors from: any text
# file of name = "#RRGGBB" pairs, such as a Neovim Lua palette. It is read each
# time the menu opens.
EDITOR_THEME = "~/.config/nvim/lua/config/theme_colors.lua"
THEME_COLOR = re.compile(r"\b(\w+)[\"']?\s*[=:]\s*[\"']#([0-9a-fA-F]{6})[\"']")
# Colors offered by the menu, as (menu letter, label, names to look up in the
# editor theme, kitty color table index to use when the theme has none of
# them). Orange and purple have no counterpart among the ANSI colors and are
# left out then. A colored tab shows its title in the color while inactive and
# the color as its highlight while active.
TAB_COLORS = (
    ("r", "Red", ("red",), 1),
    ("o", "Orange", ("orange",), None),
    ("y", "Yellow", ("yellow",), 3),
    ("g", "Green", ("green",), 2),
    ("c", "Cyan", ("cyan",), 6),
    ("b", "Blue", ("blue",), 4),
    ("p", "Purple", ("purple",), None),
    ("m", "Magenta", ("magenta", "pink"), 5),
)


def menu_colors() -> list[tuple[str, str, int]]:
    """Return (menu letter, label, 0xRRGGBB) for each color the menu offers."""
    try:
        text = Path(EDITOR_THEME).expanduser().read_text()
    except (OSError, UnicodeDecodeError):
        text = ""
    theme: dict[str, int] = {}
    for name, rgb in cast(list[tuple[str, str]], THEME_COLOR.findall(text)):
        _ = theme.setdefault(name.lower(), int(rgb, 16))
    table = get_options().color_table
    colors: list[tuple[str, str, int]] = []
    for letter, label, names, ansi in TAB_COLORS:
        rgb = next((theme[name] for name in names if name in theme), None)
        if rgb is None and ansi is not None:
            rgb = table[ansi]
        if rgb is not None:
            colors.append((letter, label, rgb))
    return colors


def index_color(template: str | None, title: int) -> int:
    """Return the index color a title template sets, or the title color."""
    match = INDEX_COLOR.search(template or "")
    return int(match.group(1), 16) if match else title


class TabSlide(NamedTuple):
    layout: tuple[int, int, int]
    tab_id: int
    source: tuple[int, int]
    target: tuple[int, int]
    started: float
    # Highlight colors at the source and at the target as 0xRRGGBB. The
    # highlight fades from one to the other while it slides.
    source_highlight: int
    highlight: int

    def remaining(self, now: float) -> float:
        """Return the eased share of the slide still to go, 0 at rest."""
        return (1 - min(1.0, max(0.0, (now - self.started) / SLIDE_SECONDS))) ** 3

    def bounds(self, now: float) -> tuple[int, int]:
        remaining = self.remaining(now)

        def at(start: int, end: int) -> int:
            return round(end + (start - end) * remaining)

        return at(self.source[0], self.target[0]), at(self.source[1], self.target[1])

    def control_value(self, now: float, title_colors: int) -> int:
        """Pack the fade progress and the number of title colors."""
        progress = round((1 - self.remaining(now)) * 31)
        return progress | (title_colors << 5)


def slide_marker_color(value: int, signature: int) -> int:
    packed = value | (signature << 13)
    # Widely spaced sRGB levels survive Kitty's linear-color framebuffer.
    channels = [96 + 5 * ((packed >> shift) & 31) for shift in (10, 5, 0)]
    return as_rgb((channels[0] << 16) | (channels[1] << 8) | channels[2])


native_update_horizontal = cast(
    Callable[[TabBar, Sequence[TabBarData]], bool],
    getattr(
        TabBar.update_horizontal, "_native_update_horizontal", TabBar.update_horizontal
    ),
)
vars(draw_tab)["_slide_lite"] = True


def update_horizontal(self: TabBar, data: Sequence[TabBarData]) -> bool:
    changed = native_update_horizontal(self, data)
    if (
        not getattr(self.draw_func, "_slide_lite", False)
        or "active-tab-slide-lite" not in get_options().custom_shaders
    ):
        return changed

    active = next((tab for tab in data if tab.is_active), None)
    extent = next(
        (
            item.x
            for item in self.tab_extents
            if active is not None and item.tab_id == active.tab_id
        ),
        None,
    )
    if active is None or extent is None:
        vars(self)["_tab_slide"] = None
        return changed

    screen = self.screen
    g = self.window_geometry
    _, _, viewport_width, _, cell_width, cell_height = viewport_for_window(
        self.os_window_id
    )
    target = (g.left + extent.start * cell_width, g.left + extent.end * cell_width)
    layout_key = (viewport_width, cell_width, cell_height)
    draw_data = self.draw_data
    highlight = draw_data.tab_bg(active)
    now = time.monotonic()
    old = cast(TabSlide | None, getattr(self, "_tab_slide", None))
    if old is None or old.layout != layout_key:
        slide = TabSlide(
            layout_key, active.tab_id, target, target, now, highlight, highlight
        )
    elif old.tab_id != active.tab_id:
        slide = TabSlide(
            layout_key,
            active.tab_id,
            old.bounds(now),
            target,
            now,
            old.highlight,
            highlight,
        )
    else:
        slide = old._replace(target=target, highlight=highlight)

    animating = slide.source != slide.target and now - slide.started < SLIDE_SECONDS
    if not animating:
        slide = slide._replace(source=target, source_highlight=highlight)
    vars(self)["_tab_slide"] = slide

    # Publish the bounds even when the highlight is at rest, so the shader
    # draws the rounded shape from coordinates instead of guessing the tab
    # edges from pixels (tall glyphs such as '/' reach the edge scanline).
    # The record must end in the last column, where the shader looks for it.
    # A crowded bar leaves no room: kitty's square highlight is shown then.
    # The colors are the ones kitty drew the tabs in, per-tab colors set from
    # the menu or with `kitten @ set-tab-color` included. The shader recovers
    # the text under the moving highlight by matching pixels against them.
    titles = list(
        dict.fromkeys(draw_data.tab_fg(tab) for tab in data if not tab.is_active)
    )
    active_title = draw_data.tab_fg(active)
    inactive_title = (
        int(draw_data.inactive_fg) if active.inactive_fg is None else active.inactive_fg
    )
    colors = (
        *titles,
        index_color(draw_data.title_template, int(draw_data.inactive_fg)),
        active_title,
        index_color(
            draw_data.active_title_template or draw_data.title_template, active_title
        ),
        slide.source_highlight,
        highlight,
        inactive_title,
    )
    values = (
        slide.control_value(now, len(titles)),
        *slide.bounds(now),
        *target,
        g.left,
        cell_height,
        cell_width,
    )
    line = screen.line(0)
    after_tabs = max(item.x.end for item in self.tab_extents)
    slot = screen.columns - len(colors) - len(values)
    if (
        slot <= after_tabs
        or len(titles) > MAX_TITLE_COLORS
        or not all(line[x] in (" ", "\x00") for x in range(slot, screen.columns))
        or any(value < 0 or value >= 8192 for value in values)
    ):
        vars(self)["_tab_slide"] = slide._replace(
            source=target, source_highlight=highlight
        )
        return changed

    cursor = screen.cursor
    previous_x, previous_bg = cursor.x, cursor.bg
    cursor.x = slot
    for color in colors:
        cursor.bg = as_rgb(color)
        screen.draw(" ")
    for value, signature in zip(values, RECORD_SIGNATURE):
        cursor.bg = slide_marker_color(value, signature)
        screen.draw(" ")
    cursor.x, cursor.bg = previous_x, previous_bg

    if animating and not getattr(self, "_tab_slide_timer", None):

        def next_frame(_timer_id: int | None) -> None:
            vars(self)["_tab_slide_timer"] = None
            manager = get_boss().os_window_map.get(self.os_window_id)
            if (
                manager is not None
                and not manager.tab_bar_hidden
                and manager.tab_bar_should_be_visible
            ):
                manager.update_tab_bar_data()
                mark_tab_bar_dirty(self.os_window_id, True)

        vars(self)["_tab_slide_timer"] = add_timer(next_frame, 0.010, False)
    return changed


vars(update_horizontal)["_native_update_horizontal"] = native_update_horizontal
TabBar.update_horizontal = update_horizontal


native_handle_tab_bar_mouse = cast(
    Callable[[TabManager, float, float, int, int, int], None],
    getattr(
        TabManager.handle_tab_bar_mouse,
        "_native_handle_tab_bar_mouse",
        TabManager.handle_tab_bar_mouse,
    ),
)
vars(draw_tab)["_color_menu"] = True


def choose_tab_color(tab: Tab, window: Window | None) -> Window | None:
    """Ask for a menu color in an overlay over window and give it to tab.

    Return the overlay window.
    """
    tab_id = tab.id
    colors = menu_colors()
    current = next(
        (
            letter
            for letter, _, rgb in colors
            if rgb == tab.active_bg == tab.inactive_fg
        ),
        "d",
    )
    theme = get_options().active_tab_background.as_sharp
    choices = [f"{letter};#{rgb:06x}:{label}" for letter, label, rgb in colors]
    choices.append(f"d;{theme}:Default")

    def apply(choice: str) -> None:
        tab = get_boss().tab_for_id(tab_id)
        if not choice or tab is None:  # Escape, or the tab was closed meanwhile
            return
        rgb = next((rgb for letter, _, rgb in colors if letter == choice), None)
        tab.active_bg = tab.inactive_fg = rgb
        tab.active_fg = tab.inactive_bg = None
        tab.mark_tab_bar_dirty()

    return get_boss().choose(
        f"Color of the tab: {tab.effective_title}",
        apply,
        *choices,
        window=window,
        default=current,
        title="Tab color",
    )


def handle_tab_bar_mouse(
    self: TabManager, x: float, y: float, button: int, modifiers: int, action: int
) -> None:
    native_handle_tab_bar_mouse(self, x, y, button, modifiers, action)
    # kitty does nothing with the right button on the tab bar. Pressing it on
    # a tab opens the color menu, the way context menus open on macOS.
    if (
        button != GLFW_MOUSE_BUTTON_RIGHT
        or action != GLFW_PRESS
        or not getattr(self.tab_bar.draw_func, "_color_menu", False)
    ):
        return
    tab = self.tab_for_id(self.tab_bar.tab_id_at(int(x), int(y)))
    if tab is None:
        return
    # One menu at a time: a right click while a menu is open replaces it.
    previous = cast(int | None, getattr(self, "_color_menu_window", None))
    if previous is not None:
        get_boss().mark_window_for_close(previous)
    menu = choose_tab_color(tab, self.active_window)
    vars(self)["_color_menu_window"] = None if menu is None else menu.id


vars(handle_tab_bar_mouse)["_native_handle_tab_bar_mouse"] = native_handle_tab_bar_mouse
TabManager.handle_tab_bar_mouse = handle_tab_bar_mouse
