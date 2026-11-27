# SnapMark

A fast, lightweight native macOS screenshot markup app built for instant annotate-and-paste workflows.

## Workflow

1. Take a macOS screenshot as usual.
2. Press **`⌥⌘O`** (default, customizable via Settings / `⌘,`) to open **SnapMark** with your latest screenshot already loaded — or pick/drop/paste any image from your Mac if none is available.
3. Annotate immediately with **Handwrite** (selected by default), **Arrow**, **Rectangle**, **Circle**, **Text**, or **Crop**.
4. Click **Save** (`⌘S` or `⌘↩`). SnapMark updates the latest screenshot (preserving macOS `kMDItemIsScreenCapture` metadata), closes, and returns focus to your previous app.
5. Press your paste-latest-screenshot shortcut (such as **`⌥⌘P`** in Raycast) to paste the edited image right into your chat.

## Tools & Shortcuts

| Action | Shortcut |
| --- | --- |
| Open SnapMark globally | `⌥⌘O` (customizable) |
| Handwrite / Draw *(default)* | `1` or `D` |
| Arrow *(hold `⇧` to snap 45°)* | `2` or `A` |
| Rectangle / Square *(hold `⇧` for square)* | `3` or `R` |
| Circle / Ellipse *(hold `⇧` for circle)* | `4` or `O` |
| Text *(click to type, `↩` commits, `⇧↩` newline)* | `5` or `T` |
| Crop *(drag handles, `↩` applies)* | `6` or `X` |
| Select / Move / Resize | `V` (`⌫` deletes) |
| Stroke size down / up | `[` / `]` |
| Undo / Redo | `⌘Z` / `⇧⌘Z` |
| Choose another image | `⌘O` (or drag & drop) |
| Paste image from clipboard | `⌘V` |
| Copy edited image | `⌘C` |
| Save & return to previous app | `⌘S` or `⌘↩` |
| Save As… | `⇧⌘S` |
| Settings (shortcut, save options, quit) | `⌘,` |
| Close without saving | `⎋` or `⌘W` |

## Build & Install

Requires macOS 14+ and Swift 6+.

```bash
swift test
./Scripts/install.sh
```

This builds a release bundle, signs it ad-hoc, installs it to `/Applications/SnapMark.app`, and launches it in the background.
