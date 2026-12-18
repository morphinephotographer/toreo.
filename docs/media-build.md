# Standalone media build for Apple Silicon

Toreo 1.0.0 looks exclusively in its signed app bundle under Contents/Resources/Media.
The build inputs are not tracked in Git. Put the following four files in
`.build/vendor` or point `TOREO_MEDIA_VENDOR` to their directory.

| Filename | Build input |
|---|---|
| yt-dlp_macos.zip | [yt-dlp 2026.12.12 macOS directory build](https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_macos.zip), keep zipped |
| deno | [Deno 2.9.9 macOS arm64](https://github.com/denoland/deno/releases/download/v2.9.9/deno-aarch64-apple-darwin.zip), extract executable |
| ffmpeg and ffprobe | [Martin Riedl macOS Apple Silicon release](https://ffmpeg.martin-riedl.de/), FFmpeg 9.1, extracted executables |

Run `bash build.sh`. The staging step verifies tools/media-sha256.txt before extracting files and checks code signatures. If updating a vendor build, review its origin, licenses and checksums before updating the pins. Run `TOREO_TEST_APP="/absolute/path/Toreo.app" bash Tests/media-check.sh` to test that exact bundle. The app does not fetch executables or use PATH to locate the four tools.

The media tests generate local clips and launch a loopback server. No external accounts or media URLs are required. The app's optional clipboard watcher still avoids competing with CopyBar when both run. Manual downloads work regardless of that preference.

For the macOS arm64 build 1795207104_9.1, extract [ffmpeg](https://ffmpeg.martin-riedl.de/download/macos/arm64/1795207104_9.1/ffmpeg.zip) and [ffprobe](https://ffmpeg.martin-riedl.de/download/macos/arm64/1795207104_9.1/ffprobe.zip).
See the [build recipe](https://git.martin-riedl.de/ffmpeg/build-script), [dependency versions](https://ffmpeg.martin-riedl.de/download/macos/arm64/1795207104_9.1/versions.txt) and [FFmpeg source](https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz).
