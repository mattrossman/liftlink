format = "UDZO"
filesystem = "APFS"
files = ["build/LiftLink.app", "assets/Instructions.txt"]
symlinks = {"Applications": "/Applications"}
background = "assets/dmg-background.png"
window_rect = ((160, 160), (600, 350))
icon_size = 64
icon_locations = {
    "LiftLink.app": (174, 105),
    "Applications": (426, 105),
    "Instructions.txt": (523, 252),
}
