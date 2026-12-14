"""Nagi のディスクイメージ用 Finder 表示設定。"""

from pathlib import Path

app = Path(defines["bundle"])
files = [str(app)]
symlinks = {"Applications": "/Applications"}
icon = str(app / "Contents" / "Resources" / "Nagi.icns")
background = defines["backdrop"]
format = "ULFO"
filesystem = "HFS+"
window_rect = ((226, 170), (680, 424))
default_view = "icon-view"
icon_size = 96
text_size = 13
icon_locations = {"Nagi.app": (209, 200), "Applications": (471, 200)}
