# Gif2mp4 CLI

`Gif2mp4.app` includes a built-in terminal command called `gif2mp4`.

## Where it is installed

When you open `Gif2mp4.app`, the app automatically installs or refreshes this command:

```bash
/usr/local/bin/gif2mp4
```

If you move the app, open it once in its new location so the command can refresh.

## How it works

- The terminal command is a small wrapper script.
- That wrapper forwards your command to the real CLI bundled inside `Gif2mp4.app`.
- If the app has been deleted or moved without being reopened, the wrapper removes itself and tells you to reopen the app.

## Basic usage

```bash
gif2mp4 /path/to/file.gif
gif2mp4 /path/to/folder
gif2mp4 /path/to/one.gif /path/to/two.gif
```

Folders are scanned recursively for GIF files.

## Options

```bash
--hevc
--h264
--keep-originals
--delete-originals
--high-quality
--standard-quality
--help
```

If you do not pass options, the CLI uses the same saved settings as the app.
