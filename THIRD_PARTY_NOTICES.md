# Licensing and third-party components

The original toreo. source code, artwork, and documentation in this repository
are available under the MIT License in LICENSE.

The application links to Transmission 4.1.4, revision
a6d907d9ea2313143af714d7830feb6c1b60b84c. Transmission is available under GPLv2
or GPLv3, with an additional OpenSSL linking permission. The combined application
is distributed under GPLv3. The MIT terms for the original toreo. files remain
available for those files.

The build applies Engine/patches/libpsl-path.patch to store only the public
suffix list filename in generated metadata.

The application bundle includes Transmission-COPYING and
Transmission-licenses, including the full GPLv3 text. Other dependencies retain
their own copyright and license notices.

Each public release includes a corresponding source archive containing the
toreo. source, the pinned Transmission source and its submodules, and the build
scripts. Build instructions are included in that archive.

Transmission source and license
https://github.com/transmission/transmission/tree/4.1.4
https://github.com/transmission/transmission/blob/4.1.4/COPYING

## Media tools in the 1.0.0 release

The Media directory contains separate command-line programs invoked via Process.
- yt-dlp 2026.12.12 (Unlicense), including yt-dlp-ejs and the third-party notices in yt-dlp/_internal/THIRD_PARTY_LICENSES.txt. https://github.com/yt-dlp/yt-dlp
- Deno 2.9.9 (MIT). https://github.com/denoland/deno
- FFmpeg and FFprobe 9.1, GPLv3-enabled Apple Silicon builds by Martin Riedl. https://ffmpeg.org/ and https://www.martin-riedl.de/

License texts are in Media/Licenses.
The release source archive includes Transmission and its submodules under
vendor/transmission. Use TRANSMISSION_SOURCE="$PWD/vendor/transmission" to build.
FFmpeg build recipe and version manifest: see docs/media-build.md.
