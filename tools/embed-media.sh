#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
vendor="${TOREO_MEDIA_VENDOR:-$root/.build/vendor}"
dest="${1:?Pass the target app}/Contents/Resources/Media"
if [[ ! -d "$vendor" ]]; then
  echo 'Missing media packages. See docs/media-build.md.' >&2
  exit 1
fi
(cd "$vendor" && shasum -a 256 -c "$root/tools/media-sha256.txt")
[[ ! -e "$dest" ]] || { echo 'Use a fresh staging directory for media.' >&2; exit 1; }
mkdir -p "$dest/yt-dlp"
ditto -x -k "$vendor/yt-dlp_macos.zip" "$dest/yt-dlp"
for name in deno ffmpeg ffprobe; do
  install -m 755 "$vendor/$name" "$dest/$name"
done
for name in yt-dlp/yt-dlp_macos deno ffmpeg ffprobe; do
  test -x "$dest/$name"
  codesign --verify --strict "$dest/$name"
done
ditto "$root/MediaLicenses" "$dest/Licenses"
cp "$root/tools/media-sha256.txt" "$dest/Licenses/"
