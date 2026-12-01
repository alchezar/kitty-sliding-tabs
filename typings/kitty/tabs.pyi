# Minimal stubs for the part of kitty used by tab_bar.py, taken from the
# kitty 0.51.1 sources. kitty's Python modules exist only inside kitty.

class TabManager:
    tab_bar_hidden: bool
    @property
    def tab_bar_should_be_visible(self) -> bool: ...
    def update_tab_bar_data(self) -> None: ...
