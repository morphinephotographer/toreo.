# Toreo Downloads for Safari (macOS)

The public 1.0.0 ZIP ships without a Safari extension. The following instructions apply to builds compiled with the Safari target and a matching signing identity. Enable it in **Safari → Settings → Extensions**. On each trusted site where you want automatic capture, open the Toreo button and enable **Allow on this site**. It handles direct HTTP(S) links with the HTML download attribute or a recognized file extension, before Safari starts the download. Use **Enable automatic downloads for this site** in the right-click menu if Safari dismisses the popup while asking for a site permission. **Download with Toreo** gives an explicit handoff for other direct file URLs. Existing Safari downloads cannot be moved. Blob URLs, JS-only actions, links requiring browser session cookies, and later-expiring URLs are not supported in this version. No Safari cookies are copied.

The extension calls the native handler; both processes share a private App Group inbox. Toreo atomically claims the request before the extension acknowledges the click. Rejected automatic handoffs replay the browser's original link. Toreo downloads independently of Safari. Its queue and partial files survive quitting/restarting Toreo. A lost connection retries with bounded backoff. Resumption requires the same strong ETag on the initial and resumed responses and a compatible byte range; a server returning incompatible data does not overwrite the partial file. Manually clearing or restarting a failed transfer archives its staged bytes first, even if the checkpoint is missing. Clearing such a row reveals the recovery file in Finder.

## Automatic capture in 0.6.0

In addition to file suffixes, Toreo recognizes explicit attachment parameters, named download/export links, GitHub release assets, Dropbox file shares with dl=1 and MediaFire download buttons on HTTPS download hosts. The extension passes the original query without a preliminary network request. Preview pages and ambiguous parameters stay in Safari. The native client follows up to ten redirects per request and rejects HTTPS downgrades. Resuming requires the same final URL and strong ETag.

## Build

- Baseline: `./build.sh`, still builds without the Safari extension.
- Local package for development: `TOREO_BUILD_SAFARI=1 ./build.sh`. Ad-hoc signatures are not a normal signed Safari installation, and macOS denied the extension write access to the App Group in a live Safari 27.2 test (Cocoa error 513). Do not use this package as a production update.
- Apple Development build for this Mac: `TOREO_BUILD_SAFARI=1 TOREO_SIGN_MODE=development ./build.sh`. Create or import an Apple Development identity via Xcode → Settings → Apple Accounts → Personal Team → Manage Certificates. This mode uses no distribution timestamp.
- Signed build: `TOREO_BUILD_SAFARI=1 TOREO_SIGN_IDENTITY="Developer ID Application: …" ./build.sh`. Both bundles use the same Apple team and a team-prefixed macOS App Group. Notarize and staple before external distribution.
- Tests: `Tests/check.sh` runs a loopback HTTP server, interrupts transfers, checks SHA-256 after resume, and tests that Safari click logic does not duplicate downloads or intercept normal/modified clicks. It does not simulate Safari signing or permissions.

## Live acceptance on a signed Mac

Open Toreo, enable the extension, then run `python3 Tests/range_server.py 8765` and open `http://127.0.0.1:8765/` in Safari. Enable that site in the toolbar. Click **Download test ZIP** normally: check that one Safari row appears in Toreo and that Safari’s download list does not get a duplicate. The first simulated server disconnect should recover at the saved offset. Repeat with Safari closed immediately after handoff, and with the site disabled (Safari should handle the click). Check a regular navigation link, an ordinary torrent, and a private link that requires login. This fixture transfers deterministic test bytes (not an actual ZIP archive).

## Shared files in 0.7.0

Paste a single public Google Drive file link or Dropbox file link and press Return. In Safari, use Download with Toreo on a sharing link. Simply opening a preview remains normal navigation. Toreo preserves the original sharing URL in its local queue for Open in Safari. The queue can contain access keys and should be kept private.

Supported inputs include Drive file previews and open-by-ID links, plus Dropbox /s/ and /scl/fi/ shares. The app does not sign in, copy Safari cookies, accept confirmation screens or recursively download folders. If the service asks for permission or confirmation, use Open in Safari on the failed row.
