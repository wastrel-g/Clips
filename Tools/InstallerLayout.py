"""Place Finder's real drag source and destination on the installer artwork."""
import argparse
import json
from pathlib import Path

from ds_store import DSStore
from mac_alias import Alias


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("volume", type=Path)
    parser.add_argument("layout", type=Path)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    volume = args.volume.resolve()
    layout = json.loads(args.layout.read_text())
    width, height = layout["width"], layout["height"]
    x, y = layout["iconX"], layout["iconY"]
    icons = {"Clips.app": (x, y), "Applications": (width - x, y)}
    background = volume / ".background" / "Wave.tiff"
    store_file = volume / ".DS_Store"
    if not (volume / "Clips.app").is_dir() or not background.is_file():
        raise ValueError("Missing installer content")
    if (volume / "Applications").readlink() != Path("/Applications"):
        raise ValueError("The installer must link to Applications")
    if not volume.is_mount():
        raise ValueError("Expected a mounted disk image")

    view = {
        "ShowStatusBar": False,
        "ShowSidebar": False,
        "ShowToolbar": False,
        "ShowTabView": False,
        "ShowPathbar": False,
        "ShowPreviewPane": False,
        "SidebarWidth": 0,
        # Finder includes its title bar in the saved bounds.
        "WindowBounds": "{{400, 216}, {%d, %d}}" % (width, height + 32),
    }
    options = {
        "viewOptionsVersion": 1,
        "backgroundType": 2,
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "arrangeBy": "none",
        "showIconPreview": True,
        "showItemInfo": False,
        "labelOnBottom": True,
        "textSize": 13.0,
        "iconSize": float(layout["iconSize"]),
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
    }
    if not args.verify:
        target = Alias.for_file(str(background))
        # Never ship a path into the builder's home directory or staging area.
        target.volume.posix_path = b"/Volumes/Clips"
        with DSStore.open(str(store_file), "w+") as store:
            store["."]["vSrn"] = (b"long", 1)
            store["."]["bwsp"] = view
            store["."]["icvp"] = dict(options, backgroundImageAlias=target.to_bytes())
            store["."]["vstl"] = (b"type", b"icnv")
            for name, pos in icons.items():
                store[name]["Iloc"] = pos

    with DSStore.open(str(store_file), "r") as store:
        if store["."]["bwsp"] != view or store["."]["vstl"] != (b"type", b"icnv"):
            raise ValueError("Incorrect Finder view")
        stored = store["."]["icvp"]
        alias = Alias.from_bytes(stored.pop("backgroundImageAlias"))
        if stored != options or any(store[name]["Iloc"] != pos for name, pos in icons.items()):
            raise ValueError("Icon view differs from the installer layout")
        if alias.target.cnid != background.stat().st_ino or alias.volume.name != "Clips":
            raise ValueError("The background alias points outside this installer")
        if alias.target.posix_path != "/.background/Wave.tiff" or alias.volume.posix_path != "/Volumes/Clips":
            raise ValueError("Unexpected background location")
    print(f"Verified installer layout {width} x {height}")


if __name__ == "__main__":
    main()
