<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
    <img src="docs/images/icon-light.png" width="144" alt="toreo.">
  </picture>
</p>

<h1 align="center">toreo.</h1>
**English** · [Українська](README.uk.md) · [Русский](README.ru.md)

**A download manager for the macOS menu bar.** Paste a file link and press Return, drop a torrent onto the panel, or choose video or audio for a supported media link. Track everything in one queue.

**Apple Silicon · macOS 26+ · English, Ukrainian, Russian**

## Get started

1. In **Releases**, open **Toreo 1.0.0** and download `Toreo-1.0.0-Mac.zip`.
2. Quit any running copy, unzip the archive and move **Toreo.app** to Applications. This build is ad-hoc signed and has no Apple notarization.
3. Click the waves in the menu bar for downloads. Right-click the icon for settings.

## What you can download

- **Files** — HTTP and HTTPS links, including public single-file shares from Dropbox and Google Drive. Up to three web transfers run together. Resume requires a matching file and server support.
- **Torrents** — add a magnet or .torrent, choose individual files, pause seeding or verify local data.
- **Video and audio** — choose MP4 or M4A for supported links. The media tools are bundled. Clipboard suggestions are optional and configurable by site.

## Work with the queue

Move a waiting item to the front or pause all downloads. Drag a finished web or media file to Finder, or right-click to reveal it, copy the file or copy its path. Clearing history leaves downloaded files on disk.

## Privacy and limits

Toreo stores queue state, URLs and file locations locally. Shared links may include access keys. The app has no analytics or Toreo account. Downloads connect to the selected services, and BitTorrent connects to trackers and peers.

Login pages, confirmation screens and entire cloud folders may require a browser. The public ZIP does not include the Safari extension. To enable per-site capture, build the [Safari target](Safari/README.md) with your own Apple signing identity.

## Build

Use an Apple Silicon Mac, Xcode with Swift 6.2+, CMake and Git. Prepare the [media tools](docs/media-build.md), then run `./build.sh`. The script fetches the pinned Transmission source. In the full source archive you can instead run `TRANSMISSION_SOURCE="$PWD/vendor/transmission" ./build.sh`.

[MIT](LICENSE) · [Transmission / GPLv3 & third-party notices](THIRD_PARTY_NOTICES.md)
