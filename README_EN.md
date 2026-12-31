# LibreShot

[中文](README.md) | [English](README_EN.md) · [License](LICENSE)

A free-to-use, source-available native screenshot and annotation tool for macOS.

[Download 1.3.37 (Build 112)](https://github.com/songpl-AI/LibreShot/releases/tag/v1.3.37) · [Release notes](docs/releases/1.3.37.md) · [Changelog](CHANGELOG.md)

## Features

- **Area, full-screen and scrolling capture**: Capture the screen under the pointer and annotate it; scroll, zoom and edit long captures.
- **Annotation and tool properties** include a pen, rectangles, ellipses, arrows, straight lines, text, numbers, mosaic and blur. Hold Shift to snap lines and arrows to horizontal, vertical or 45°. Each tool remembers its settings. Use sliders or exact values, choose preset or custom colors, undo edits or restore defaults.
- **Rounded rectangles and number colors**: Rounded corners, filled/outlined numbers, and independent border, fill and digit colors.
- **OCR and translation**: On-device text recognition keeps the screenshot visible for click, character-range drag selection and copying, with an editable list view for the full text; text translation and translation in place are supported. Translation requires macOS 26+; initial language-pack downloads require internet access.
- **Copy, save and pin**: New users finish by copying only, with optional Auto Save, manual Save, Save As and pins at the capture position. Zoom pins with the wheel, adjust opacity with Ctrl+wheel and edit through the context menu.
- **Custom controls** let you set shortcuts, choose a default tool and double-tap Option to start an area capture. Click a toolbar preview icon to locate a tool, then drag to reorder it, toggle visibility or edit its shortcut.

## Installation

Supports **macOS 13+, Apple Silicon and Intel**. Translation requires macOS 26+.

1. Download the DMG from [GitHub Releases](https://github.com/songpl-AI/LibreShot/releases).
2. Drag `LibreShot.app` into Applications. Quit the old app before upgrading.
3. Allow Screen Recording for captures; double-Option also requires Input Monitoring.

Packages use ad-hoc signing and are not notarized, so macOS may block opening them. See the [installation guide](docs/installation_EN.md) for checksums, opening the app and renewing upgrade permissions.

## Quick start

1. Choose area, full-screen or scrolling capture from the menu bar, or use a shortcut.
2. Select a region to annotate it or use the toolbar’s corner-style button to switch the whole capture between rounded and square corners. Before selecting, press `⌘C` to copy the magnifier’s color and exit.
3. Double-click a blank area inside the selection, press Return or click ✅ to finish. New users copy only by default. Use `⌘S` to save or `⌘⇧S` for Save As. To cancel area capture, right-click the canvas or press `Esc`.

| Action | Default shortcut |
| --- | --- |
| Area capture | `⌘⇧X` |
| Full-screen capture | `⌘⇧A` |
| Move the selection and annotations by 1 pixel | Arrow keys |
| Move the selection and annotations by 10 pixels | `Shift + Arrow keys` |

Customize capture and tool shortcuts in Settings. If you bind an arrow key combination to a tool, that shortcut takes priority. Upgrades retain existing preferences. See the [usage guide](docs/usage_EN.md) for details.

## Documentation and feedback

- [Usage guide](docs/usage_EN.md): Annotation, tool properties, saving, scrolling capture and translation.
- [Installation guide](docs/installation_EN.md): Installation, permissions and upgrades.
- [Development guide](docs/development_EN.md): Building, packaging and tests.
- [Issues](https://github.com/songpl-AI/LibreShot/issues): Report bugs or suggest improvements. Pull Requests are welcome.

## Support

Support maintenance through [GitHub Sponsors](https://github.com/sponsors/songpl-AI), or follow the WeChat account.

<img src="docs/wechat.JPG" width="200" alt="WeChat account QR code">

## License

The current source uses the [LibreShot Source-Available License](LICENSE). Individuals and organizations can use LibreShot for free, including for work and paid projects. Redistributing LibreShot or a modified version for a fee, or integrating its code or functionality into a paid product or service offered to others, requires written permission. For commercial licensing, contact the [maintainer](https://github.com/songpl-AI).

Versions released under MIT, including [v1.3.34](https://github.com/songpl-AI/LibreShot/blob/v1.3.34/LICENSE), remain available under their original license.

Copyright (c) 2026 Allen
