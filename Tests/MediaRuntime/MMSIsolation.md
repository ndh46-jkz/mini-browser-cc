Run the focused Apple probe on the PR22 candidate before another full IPA build.

```sh
xcodegen generate
xcodebuild test -project MiniBrowserCC.xcodeproj -scheme MiniBrowserCC \
  -destination 'platform=iOS Simulator,id=SIMULATOR_UDID' \
  -only-testing:MediaRuntimeTests/MMSIsolationTests/testRawManagedMediaSource \
  -resultBundlePath /tmp/minicc-mms-isolation.xcresult
```

Use Dot's established hosted simulator toolchain and runtime overlay. No fixture server or network is required. Retain console lines beginning `MMS isolation` and the per-case xcresult attachments. Record exact SHA, Xcode, OS/runtime, simulator/device and foreground state. A completed diagnostic test means the matrix ran. Inspect `opened`, `exception` and the ordered events to determine the MMS result. No decoded frames or metadata are expected because this probe appends no media bytes.

The baseline mirrors the worker's isolated content world, ephemeral data store, process pool, autoplay/inline settings, disabled AirPlay/PiP, CSP, cloned video element and disabled remote playback. It constructs ManagedMediaSource directly, creates its object URL, appends a typed video/mp4 source child, calls load and play, and observes for three seconds. Events include sourceopen/sourceclose and element lifecycle. The observation interval belongs only to this experiment. All cases detach media, remove listeners, revoke the URL and destroy their WebView.

Each named case changes one baseline variable. `pageWorld` changes only the content world. `defaultConfiguration` uses standard WKWebViewConfiguration. `noCSP` removes CSP. `srcProperty` assigns video.src instead of a typed source child. `noLoad`, `loadBeforeSource` and `noPlay` vary load/play ordering. `remoteEnabled` tests remote playback gating. `freshElement` creates an element instead of cloning. `standardControl` combines default configuration, page world and no CSP as a controlled standard WebKit comparison. The final baseline repeats the initial case to reveal order-dependent results.

Original Scriptable G.2.3D1.0 clones and replaces its video, configures muted/remote playback, calls hls.js loadSource then attachMedia, and requests play. It delegates MediaSource creation and source attachment to the library. The upstream hls.js 1.7.5 attachment path and #44 logs indicate sourceopen precedes MEDIA_ATTACHED. This raw probe isolates that boundary without either library or capture engine.

If the standard control opens and baseline fails, use the single-variable results to identify the responsible setting. If raw baseline opens, examine hls.js attachment and its video/source lifecycle next. If all raw cases fail, obtain the same probe evidence on iPhone before attributing it to the app or to the simulator. Record constructor/object URL exceptions distinctly from absence of sourceopen. Do not infer CORS or codec failure from this experiment.

Production remains at build 1040511 until Apple evidence identifies a repair. TV HOLD and real-site HLS DEVICE_PENDING apply. Preserve all eight original MediaRuntimeTests methods and STRICT gates. After an evidence-backed production repair, Dot must run all eight on the exact final repair SHA. The additional diagnostic class must not replace that suite.
