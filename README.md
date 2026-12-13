<p align="center">
  <img src="docs/icon.png" width="128" alt="Quadrat app icon">
</p>

<h1 align="center">Quadrat</h1>

<p align="center">A native macOS disk usage analyzer that draws your disk as a cushion-shaded treemap.</p>

![Quadrat in dark mode showing the treemap of Macintosh HD, with the hover card open on a Docker disk image](docs/screenshot.png)

Quadrat draws one disk as a treemap. A rectangle's area is the bytes that file or folder uses.

Choose a volume, or drop a folder on the Dock icon. Hover shows the path and the size. Click a tile to open that folder. Reveal in Finder, or move the item to the Trash.

It reads sizes and does not upload them. Deleting goes through Finder's Trash.

## Build

```bash
brew install xcodegen
scripts/install.sh
```

The script builds into `/tmp` and installs `~/Applications/Quadrat.app`. It signs with an Apple Development identity when one is on the machine, and ad hoc otherwise.

## Development

<details>
<summary>Project layout, icon generation, and checks</summary>

### Layout

- `App/` is the macOS app (XcodeGen, `project.yml`). Bundle id `app.quadrat.Quadrat`, macOS 15, hardened runtime, not sandboxed.
- `Packages/QuadratCore/` is the Swift package: the node arena, folding rule, scanner, squarified layout, and hit testing. It builds and tests on Linux.
- `scripts/make_app_icon.py` draws the app icon. Concept C (cyan lens on a treemap) is the one in `App/Assets.xcassets`.
- `scripts/install.sh` builds into `/tmp` and installs `~/Applications/Quadrat.app`.

### Icon

Regenerate the icon with:

```bash
python3 scripts/make_app_icon.py --concept C --iconset App/Assets.xcassets/AppIcon.appiconset
```

That needs Pillow and numpy.

### Checks

```bash
swift test --package-path Packages/QuadratCore
```

The app also has two headless modes used by CI:

```bash
Quadrat.app/Contents/MacOS/Quadrat --snapshot /tmp/screens
Quadrat.app/Contents/MacOS/Quadrat --perf /some/dir --out perf.json --idle-seconds 30
```

`--snapshot` writes the six screens in light and dark. `--perf` scans an in-memory tree of 1.5 million files, scans the given directory, scans `/`, then records idle CPU and frame times.

A hosted runner can return true from `CGPreflightPostEventAccess` and still drop every posted `CGEvent`. The report then has `eventDelivery` `none` and `monitorHits` 0.

Those runs time `window.sendEvent` and store the numbers under `e2e_synthetic_dispatch`. The samples never leave the process.

On a Mac where a posted event reaches Quadrat:

```bash
Quadrat.app/Contents/MacOS/Quadrat --measure-hover --out hover.json
```

</details>
