import os

defines = globals().get("defines", {})
application = os.path.abspath(defines.get("app", "dist/EndlessLo.app"))
background_path = defines.get("background")
icon_path = defines.get("icon") or os.path.join(application, "Contents/Resources/EndlessLo.icns")

format = "UDZO"
size = None
files = [(application, "EndlessLo.app")]
symlinks = {"Applications": "/Applications"}
if background_path:
    background = os.path.abspath(background_path)
if os.path.isfile(icon_path):
    icon = os.path.abspath(icon_path)

window_rect = ((200, 140), (660, 400))
icon_locations = {
    "EndlessLo.app": (180, 170),
    "Applications": (480, 170),
}
icon_size = 112
text_size = 12
hide_extensions = ["EndlessLo.app"]
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
include_icon_view_settings = True
include_list_view_settings = False
default_view = "icon-view"
arrange_by = None
