"""Render the Afar icon family from its editable HTML/CSS gallery."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from urllib.parse import urlencode

SOURCE = Path(__file__).resolve().with_name("horizons.html")
CATALOG = SOURCE.parents[2] / "App" / "Assets.xcassets"
MAC_CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"


def write_manifest(folder, **fields):
    contents = {**fields, "info": {"author": "xcode", "version": 1}}
    (folder / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")


def render(palette, chrome, temp, staging):
    name = palette["id"]
    page = SOURCE.as_uri() + "?" + urlencode({"icon": name})
    screenshot = temp / (name + ".png")
    subprocess.run([
        chrome, "--headless", "--no-first-run", "--disable-gpu", "--hide-scrollbars",
        "--force-device-scale-factor=1", "--force-color-profile=srgb", "--window-size=1050,1250",
        f"--user-data-dir={temp / 'profile'}", f"--screenshot={screenshot}", page,
    ], check=True)

    icon = staging / (name + ".appiconset")
    preview = staging / (name + "Preview.imageset")
    icon.mkdir()
    preview.mkdir()
    subprocess.run([
        "magick", screenshot, "-crop", "1024x1024+0+0", "+repage", "-strip",
        f"PNG24:{icon / 'Icon.png'}",
    ], check=True)
    subprocess.run([
        "magick", icon / "Icon.png", "-resize", "144x144", "-strip",
        f"PNG24:{preview / 'Preview.png'}",
    ], check=True)
    write_manifest(icon, images=[{
        "filename": "Icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024",
    }])
    write_manifest(preview, images=[{"filename": "Preview.png", "idiom": "universal"}])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=CATALOG, help="destination asset catalog")
    output = parser.parse_args().output
    chrome = shutil.which(os.environ.get("CHROME_BIN", MAC_CHROME))
    if not chrome:
        parser.exit(1, "Install Google Chrome or set CHROME_BIN to a Chromium executable.\n")
    if not shutil.which("magick"):
        parser.exit(1, "Install ImageMagick 7 so magick is available on PATH.\n")

    # The browser and exporter read the same palette IDs and colors.
    palette_tag = '<script id="palettes" type="application/json">'
    palette_json = SOURCE.read_text().split(palette_tag, 1)[1].split("</script>", 1)[0]
    palettes = json.loads(palette_json)
    with tempfile.TemporaryDirectory() as scratch:
        temp = Path(scratch)
        staging = temp / "icons"
        staging.mkdir()
        for palette in palettes:
            render(palette, chrome, temp, staging)
        output.mkdir(parents=True, exist_ok=True)
        if not (output / "Contents.json").exists():
            write_manifest(output)
        shutil.copytree(staging, output, dirs_exist_ok=True)
    print(f"Rendered {len(palettes)} icons and Settings previews to {output}")


if __name__ == "__main__":
    main()
