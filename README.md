# Gif2mp4

`Gif2mp4` is a small macOS app for converting GIFs into MP4 files, with matching terminal support built into the app bundle.

## App

- Drop one or more GIFs onto the window, or drop folders to scan recursively.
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
