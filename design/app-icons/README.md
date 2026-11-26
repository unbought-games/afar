# Afar app icons

Open `horizons.html` in a browser to compare the five palettes. Select an icon to enlarge it. The file contains the CSS drawing, layer order, and palette values. Edit it to change either the gallery or the exported artwork.

## Drawing recipe

Use a 16-unit square. The outer arc, sun, and moon come from circles with diameters of 32, 8, and 2 units. Offset radial masks cut the thin rim and the crescent moon. Place the sun at (4, 11) and the moon at (4.1, 4.75), measured from the top left to the top left of each circle.

Paint the sky and atmospheric gradient first, then the moon halo, crescent, sun, and arc. Paint the near-black ground last. Its 64-unit-wide ellipse starts at y = 12.15, hiding the lower sun and the foot of the arc. Each palette sets the sky, atmosphere, rim, sun, moon, and glow colors on this same drawing.

## Regenerate the Xcode assets

From the repository root, run:

```sh
python3 design/app-icons/render.py
```

The exporter uses Python 3.8+, Google Chrome, and ImageMagick 7 (`magick` on PATH). On macOS it finds Chrome in Applications. Set `CHROME_BIN` to use another Chrome or Chromium executable. The original exports used Chrome 158.0.8127.36 and ImageMagick 7.1.1-41 on macOS. Rendering or PNG encoding can vary between tool versions.

For each palette the exporter writes an opaque 1024 × 1024 sRGB icon, a 144 × 144 Settings thumbnail, and their Xcode manifests under `App/Assets.xcassets`. To reproduce the installed assets exactly, the exporter draws a 1050 × 1050 tile with the gallery’s rounded corners on its cream background, then crops the upper-left 1024 × 1024 pixels. It derives each thumbnail from that crop. First Light is the default in `project.yml`, which also registers the four alternate icons.

To compare a fresh render with the app assets in a separate directory:

```sh
scratch=$(mktemp -d)
python3 design/app-icons/render.py --output "$scratch/Assets.xcassets"
diff -qr "$scratch/Assets.xcassets" App/Assets.xcassets
```

The diff also lists `LaunchBackground.colorset`, which the exporter does not write.

## Launch animation

The launch screen draws this recipe live in `Apple/Shared/Launch/Horizon.metal` instead of showing the exported image, using the palette of the icon chosen in Settings. It leaves out the tile, sky, and ground: the light sits directly on a black or white background, which stands in for the ground. `Apple/Shared/AppIcon.swift` repeats the palette values; `Tests/HorizonPaletteTests.swift` fails if they drift from `horizons.html`. Change the geometry in both the CSS and the shader.
