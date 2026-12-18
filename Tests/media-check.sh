#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export TOREO_TEST_APP="${TOREO_TEST_APP:-$PWD/toreo..app}"
media="$TOREO_TEST_APP/Contents/Resources/Media"
for tool in yt-dlp/yt-dlp_macos deno ffmpeg ffprobe; do
    test -x "$media/$tool" && test ! -L "$media/$tool" || exit 1
done
DENO_NO_UPDATE_CHECK=1 "$media/deno" eval "if (6 * 7 !== 42) Deno.exit(1)"
echo "PASS bundled Deno executes JavaScript"
mkdir -p .build
tmp="$(mktemp -d "$PWD/.build/media-check.XXXXXX")"
server=""
cleanup() {
    if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
"$media/ffmpeg" -loglevel error \
    -f lavfi -i color=blue:size=160x120 -f lavfi -i sine=frequency=440 -t 1 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac "$tmp/sample.mp4"
"$media/ffmpeg" -loglevel error \
    -f lavfi -i color=green:size=160x120 -f lavfi -i sine=frequency=660 -t 1 -c:v libvpx-vp9 -deadline realtime -c:a libopus "$tmp/other-codecs.webm"
printf 'invalid data' > "$tmp/broken.mp4"
python3 -c 'import http.server, os, sys
os.chdir(sys.argv[1])
class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/slow.mp4":
            return super().do_GET()
        import time
        self.send_response(200)
        self.send_header("Content-Type","video/mp4")
        self.send_header("Content-Length","16777216")
        self.end_headers()
        for _ in range(256):
            self.wfile.write(bytes(65536))
            time.sleep(.1)
server=http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler)
print(server.server_port,flush=True)
server.serve_forever()' "$tmp" >"$tmp/port" 2>"$tmp/server.log" &
server=$!
xcrun swiftc -swift-version 6 -D MEDIA_TEST Sources/Media{Download,Process,Link,Panel}.swift Sources/Localization.swift Tests/MediaChecks.swift -o "$tmp/check"
"$tmp/check" "$tmp" "http://127.0.0.1:$(cat "$tmp/port")/sample.mp4"
