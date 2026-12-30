# Media runtime acceptance

Run these tests on the exact EA candidate. The hosted tests drive `WebController`, `TabWebCoordinator`, `BrowserStore`, `CCCLBSourceReader`, `CCCLBController` and `CCCLBWorker` with real WKWebViews in an iOS simulator. They include a local-only AVFoundation timing and frame-size experiment. The iPhone result is a separate acceptance gate.

## Start the controlled fixture server on the Mac

```sh
mkdir -p /tmp/minicc-media-fixtures
curl --fail --silent --show-error --location \
  https://raw.githubusercontent.com/mdn/interactive-examples/13024db581b08fae11a0ca229497198b9b0534e7/live-examples/media/cc0-videos/flower.mp4 \
  -o /tmp/minicc-media-fixtures/flower.mp4
shasum -a 256 /tmp/minicc-media-fixtures/flower.mp4
ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc2=size=320x180:rate=24 -t 20 -an \
  -c:v libx264 -g 24 -hls_time 2 -hls_list_size 0 /tmp/minicc-media-fixtures/fixture.m3u8
python3 Tests/MediaRuntime/serve.py /tmp/minicc-media-fixtures
```

The flower asset SHA-256 is `0cd83d944a6ca7822b4a8306cecc60a36e859b041f6702c6a1ad9ead78924451`. The server binds to loopback and serves a flower asset with anonymous CORS, a denied route with identical bytes, a synthetic HLS VOD, a delayed player, a cross-origin frame fixture, a fetch fixture and a real HTTP 204 route. It supports byte ranges and keeps no request logs.

The denied HLS route serves a valid manifest without CORS. The HLS fallback fixture returns 404 for the first manifest GET for a unique case and then serves the valid playlist and segments. The worker test separately checks manifest parsing, segment buffering, metadata, seekability, decoded and verified frames, report validity, JPEG validity and cleanup. The hosted suite still contains eight tests.

Retain the `CCCLB bundled HLS fixture` line and any `Direct media discovery` or `worker terminal state` failure from the hosted test log. The HLS line reports support and MSE/MMS availability, load milestones, bounded errors, player state, frame counts and the terminal result. Direct media failures report which identity fields still match through projection recovery. These records exclude media URLs.

The shipped library is the unmodified `hls.js@1.7.5` light UMD bundle (`dist/hls.light.min.js` from npm, SHA-256 `f7e2119b620b9e46b765e9fb85c4ef8a6295b07cf29b87907425103d76518a7f`). Its upstream license is bundled beside it. MiniCC injects it only into the isolated capture worker for HLS jobs. Native MP4 and HLS retain their existing player. When bundled HLS needs Managed Media Source after an opaque native document fails, the worker navigates once to static app HTML on a temporary loopback port. The server closes after bootstrap. WebKit still requests the original manifest and segments under CORS. The hosted fallback checks the `loopbackDocument` milestone when MMS is present, then requires attachment, buffering, a decoded frame and a validated JPEG. Device TRACE records `ccclbBackend=2` after verifying the loopback document origin.

## Run the Apple integration tests

```sh
xcodegen generate
xcrun simctl list devices booted
xcodebuild test -project MiniBrowserCC.xcodeproj -scheme MiniBrowserCC \
  -destination 'platform=iOS Simulator,id=SIMULATOR_UDID' -only-testing:MediaRuntimeTests
```

Run Darwin STRICT and build the unsigned IPA with Xcode 16.4 and iOS SDK 18.5 on the same SHA. The integration tests are opt-in because the fixture server and a booted simulator are required. Their AVFoundation test covers local and unprotected MP4 only. Use its sample times and image bounds to evaluate a future backend alongside the existing frame validation, crop, duplicate detection and memory budget.

## iPhone 11, iOS 18.7, LiveContainer

1. Open the public MDN flower URL with and without a query string. Enter CCCLB while the page is loading. Check bounded recovery and `Dò lại` within the same workspace. Reload or change the tab or URL during recovery and confirm the old source expires.
2. Open Get Video on a delayed player and iframe page. Check link merging, byte-preserved queries, custom blocked patterns, and distinct empty, filtered, partial, stale and timeout messages.
3. Capture MP4 from a controlled HTTPS page hosting the same-origin MP4 without CORS; run the same media cross-origin with and without anonymous CORS. Use a valid certificate, anonymous fixtures and a fresh session. Check the selected origin mode in diagnostics. Check active tab media and PiP stay under user control.
4. Capture native HLS VOD with CORS and from a verified same-origin HTTPS page. Exercise the bundled fallback with a controlled manifest rejection followed by a readable playlist and segments. Then test denied CORS, expired playlists, segment HTTP errors, incompatible codecs and DRM. Compare the origin context and fallback events in the trace. Include the previously reported 929-second player candidate if available through the normal authorized session. Keep real locators out of shared diagnostics.
5. Cancel during readiness, selection, media load, and seek. Repeat with backgrounding, a memory warning, and WebContent termination. Verify a new job can start after cleanup. Compare Vault and browser state before and after preview. Save from a distinct page only after explicit confirmation.
6. On cold launch and after foreground, open Tabs and Settings on their first tap. Repeat open and dismiss, including selection and close/undo from Tabs. Record any blank sheet or retained feedback surface.
7. Confirm a Vault thumbnail and its detail both display, then leave the detail visible for 30 seconds. Check the diagnostic trace for repeated `vaultDecode` on that visible image.
8. Start PiP, then run CCCLB from an authorized source while the app is active. Observe both sessions and verify that finishing, canceling and memory-pressure cleanup leave PiP under user control. Attach a usable sheet and privacy-safe stage records to the device result. Keep this candidate at DEVICE_PENDING until the iPhone checks run.

## Astra 2 candidate

Use the exact candidate SHA and isolated bundle. The earlier test counts are historical. Include `testVaultLocalMediaRoundTrip` in addition to the existing cases. This exercises ImageIO, local AVAsset validation, two-interval export, input preservation and HLS rejection. The local fixture server is test-only. The app's public downloader accepts direct HTTPS and does not inherit WebKit credentials.

Also check authorized direct HTTPS MP4 with speech or a visible sync cue and audio, portrait rotation, VFR, a silent file, expired links, partial transfers, low space, cancellation and background suspension. Check all output boundaries and A/V sync on both merge and split. Verify source survival on failed or interrupted output. Compare actual bytes/min, perceived text and image quality and A/V quality on the device when acceptance is scheduled.
