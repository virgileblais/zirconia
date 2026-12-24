"""Create and verify a Finder drag-and-drop disk image without launching Finder."""

import os
import plistlib
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

from dmgbuild import build_dmg
from ds_store import DSStore
from mac_alias import Alias


def verify(image, app, icons, background):
    subprocess.run(["hdiutil", "verify", image], check=True)
    devices = subprocess.check_output(
        ["hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", image]
    )
    entities = plistlib.loads(devices)["system-entities"]
    volume = Path(next(item["mount-point"] for item in entities if "mount-point" in item))
    try:
        if not (os.statvfs(volume).f_flag & os.ST_RDONLY):
            raise ValueError("Expected a read-only installer")
        bundled_app = volume / app.name
        visible = {p.name for p in volume.iterdir() if not p.name.startswith(".")}
        if (
            visible != set(icons)
            or bundled_app.is_symlink()
            or not bundled_app.is_dir()
            or os.readlink(volume / "Applications") != "/Applications"
        ):
            raise ValueError("Expected only the app and an Applications shortcut")

        with DSStore.open(str(volume / ".DS_Store"), "r") as store:
            if store["."]["icvl"][1] != b"icnv" or any(
                store[name]["Iloc"] != position for name, position in icons.items()
            ):
                raise ValueError("Unexpected Finder icon layout")
            alias = Alias.from_bytes(store["."]["icvp"]["backgroundImageAlias"])
            target = volume / ".background.tiff"
            if (
                alias.target.posix_path != "/" + target.name
                or target.stat().st_ino != alias.target.cnid
                or target.read_bytes() != background.read_bytes()
            ):
                raise ValueError("Invalid installer background")

        subprocess.run(["diff", "-rq", app, bundled_app], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", bundled_app], check=True)
    finally:
        subprocess.run(["hdiutil", "detach", volume], check=True)


def package(app, output, background):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    if output.name != f"{app.stem}-{version}.dmg":
        raise ValueError("Installer filename does not match the app version")
    icons = {app.name: (140, 126), "Applications": (420, 126)}
    settings = {
        "format": "UDZO",
        "compression_level": 9,
        "files": [str(app)],
        "symlinks": {"Applications": "/Applications"},
        "icon": str(app / "Contents/Resources" / info["CFBundleIconFile"]),
        "background": str(background),
        "window_rect": ((180, 150), (560, 308)),
        "icon_locations": icons,
        "icon_size": 112,
        "text_size": 13,
    }

    # Keep the previous installer intact if creation or any check fails.
    with TemporaryDirectory(dir=output.parent, prefix=".installer-") as temp:
        image = Path(temp) / output.name
        build_dmg(str(image), f"{app.stem} {version}", settings=settings, lookForHiDPI=False)
        verify(image, app, icons, background)
        image.replace(output)


if __name__ == "__main__":
    package(*(Path(arg).absolute() for arg in sys.argv[1:]))
