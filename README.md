# Gif2mp4

`Gif2mp4` is a small macOS app for converting GIFs into MP4 files, with matching terminal support built into the app bundle.

## Development requirements

- macOS 27 or later.
- Full Xcode with Swift 6.4 or later. Command Line Tools alone do not provide the Swift Testing macro plug-in used by this project.

Before building, select Xcode with `xcode-select`. The packaging script runs the test suite and stops if Xcode or code signing is not available.

## App

- Drop one or more GIFs onto the window, or drop folders to scan recursively.
- Click **New Window** or press **⌘N** to run another batch. Each window starts idle with the latest saved settings. Changes only affect future drops in that window and defaults for new windows.
- Up to three windows scan or convert at once, one item per window. Waiting windows take turns after each scan or conversion.
- A drop that overlaps an active batch is rejected in full. Cancel or close a busy window to stop just that batch. Completed files are kept.
- Converted MP4 files are written beside the originals.
- The app remembers the current toggle settings between launches.

## Terminal command

The packaged app includes a real bundled CLI. When you launch `Gif2mp4.app`, it automatically installs or refreshes the terminal command:

```bash
gif2mp4 <file-or-folder> [more paths...]
```

If the app moves, launch it once in the new location and the command will refresh automatically.

### CLI options

```bash
gif2mp4 --help
```

Supported overrides:

- `--hevc`
- `--h264`
- `--keep-originals`
- `--delete-originals`
- `--high-quality`
- `--standard-quality`

Without flags, the CLI inherits the saved app toggle settings.
