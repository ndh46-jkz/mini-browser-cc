// MiniCC — WebViewScripts.swift (extracted verbatim from WebViewPool.swift)
import Foundation

enum WebViewScripts {
    static let imgTrackerJS = """
    (function() {
        if (window.__miniccImgTrackerInstalled) return;
        window.__miniccImgTrackerInstalled = true;
        window.__miniccLastImageURL = "";
        function captureImage(ev) {
            try {
                var el = ev.target;
                if (!el || !el.closest) { window.__miniccLastImageURL = ""; return; }
                var img = el.closest('img');
                if (!img) {
                    var t = ev.touches && ev.touches[0];
                    if (t) {
                        var hit = document.elementFromPoint(t.clientX, t.clientY);
                        img = hit && hit.closest ? hit.closest('img') : null;
                    }
                }
                var src = img ? (img.currentSrc || img.src || "") : "";
                if (src && (src.indexOf("http://") === 0 || src.indexOf("https://") === 0)) {
                    window.__miniccLastImageURL = src;
                } else {
                    window.__miniccLastImageURL = "";
                }
            } catch (_) {
                window.__miniccLastImageURL = "";
            }
        }
        document.addEventListener('touchstart', captureImage, { passive: true, capture: true });
        document.addEventListener('contextmenu', captureImage, { passive: true, capture: true });
    })();
    """

    static let autoPiPJS = """
    (function() {
        if (window.__miniccAutoPiPInstalled) return;
        window.__miniccAutoPiPInstalled = true;
        window.__miniccAutoPiP = false;
        window.__miniccPiPSpeed2x = false;
        var lastDiagTs = 0;
        var frameReported = false;
        function post(obj) {
            try {
                window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.miniccPiP && window.webkit.messageHandlers.miniccPiP.postMessage(obj);
            } catch (_) {}
        }
        function diag(code) {
            var now = Date.now();
            if (now - lastDiagTs < 1500) return;
            lastDiagTs = now;
            post({ type: 'diag', code: code });
        }
        function logEv(ev, info) {
            post({ type: 'log', event: ev, info: info || '' });
        }
        function pickBestVideo() {
            var vids = Array.prototype.slice.call(document.querySelectorAll('video'));
            if (!vids.length) return null;
            var playing = vids.find(function(v) { return !v.paused && !v.ended; });
            if (playing) return playing;
            vids.sort(function(a, b) {
                var ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect();
                return (rb.width * rb.height) - (ra.width * ra.height);
            });
            return vids[0];
        }
        function attemptPiP(video, fromManual) {
            if (!video) { if (fromManual) diag('no_video'); return false; }
            try {
                if (typeof video.webkitSupportsPresentationMode !== 'function' ||
                    !video.webkitSupportsPresentationMode('picture-in-picture')) {
                    if (fromManual) diag('unsupported');
                    return false;
                }
                video.webkitSetPresentationMode('picture-in-picture');
                if (fromManual) {
                    logEv('manual_try', 'paused=' + (video.paused ? '1' : '0'));
                    setTimeout(function() {
                        try {
                            if (video.webkitPresentationMode === 'picture-in-picture') {
                                diag('pip_started');
                            } else {
                                diag('ios_denied');
                            }
                        } catch (_) {}
                    }, 600);
                }
                return true;
            } catch (e) {
                if (fromManual) diag('ios_denied');
                return false;
            }
        }
        window.__miniccTryPiP = function() {
            var v = pickBestVideo();
            attemptPiP(v, true);
            return "ok";
        };
        function bindVideo(video) {
            if (!video || video.__miniccPiPBound) return;
            video.__miniccPiPBound = true;
            video.__miniccWasPlaying = !video.paused && !video.ended;
            video.__miniccLastMode = video.webkitPresentationMode || 'inline';
            function reportVideoNet(isPlaying, isWaiting) {
                try {
                    var buf = -1;
                    if (video.buffered && video.buffered.length > 0) {
                        var end = video.buffered.end(video.buffered.length - 1);
                        buf = Math.max(0, end - (video.currentTime || 0));
                    }
                    var host = '';
                    var s = video.currentSrc || video.src || '';
                    if (s && s.indexOf('http') === 0) {
                        try { host = new URL(s).host || ''; } catch (_) {}
                    }
                    if (!host) {
                        try { host = location.host || ''; } catch (_) {}
                    }
                    post({ type: 'videoNet', playing: !!isPlaying, waiting: !!isWaiting, buffered: buf >= 0 ? Math.round(buf * 10) / 10 : null, host: host });
                } catch (_) {}
            }
            video.addEventListener('play', function() {
                video.__miniccWasPlaying = true;
                post({ type: 'frameReady', hasVideo: true, reason: 'play' });
                reportVideoNet(true, false);
                logEv('play', 'mode=' + (video.webkitPresentationMode || 'inline'));
            }, { passive: true });
            video.addEventListener('playing', function() {
                video.__miniccWasPlaying = true;
                reportVideoNet(true, false);
            }, { passive: true });
            video.addEventListener('waiting', function() {
                if (!video.paused && !video.ended) {
                    reportVideoNet(true, true);
                }
            }, { passive: true });
            video.addEventListener('stalled', function() {
                if (!video.paused && !video.ended) {
                    reportVideoNet(true, true);
                }
            }, { passive: true });
            video.addEventListener('pause', function() {
                if (video.webkitPresentationMode === 'inline') {
                    video.__miniccWasPlaying = false;
                }
                reportVideoNet(false, false);
                logEv('pause', 'mode=' + (video.webkitPresentationMode || 'inline'));
            }, { passive: true });
            video.addEventListener('ended', function() {
                video.__miniccWasPlaying = false;
                reportVideoNet(false, false);
            }, { passive: true });
            video.addEventListener('webkitpresentationmodechanged', function() {
                try {
                    var prevMode = video.__miniccLastMode || 'inline';
                    var mode = video.webkitPresentationMode || 'inline';
                    video.__miniccLastMode = mode;
                    post({ type: 'pipState', active: mode === 'picture-in-picture', mode: mode, paused: !!video.paused });
                    if (mode === 'picture-in-picture' && window.__miniccPiPSpeed2x) {
                        try {
                            if (video.__miniccPrevRate === undefined) {
                                video.__miniccPrevRate = video.playbackRate;
                            }
                            video.defaultPlaybackRate = 2.0;
                            video.playbackRate = 2.0;
                            logEv('pip_rate', 'rate=2.0');
                        } catch (_) {}
                    } else if (prevMode === 'picture-in-picture' && mode !== 'picture-in-picture' && video.__miniccPrevRate !== undefined) {
                        try {
                            var prevRate = video.__miniccPrevRate;
                            video.__miniccPrevRate = undefined;
                            video.defaultPlaybackRate = prevRate;
                            video.playbackRate = prevRate;
                            logEv('pip_rate', 'restore=' + prevRate);
                        } catch (_) {}
                    }
                    if (mode === 'picture-in-picture' && prevMode === 'fullscreen' && video.__miniccWasPlaying && video.paused && !video.ended) {
                        logEv('auto_resume', 'from=fullscreen');
                        try {
                            var p = video.play();
                            if (p && typeof p.catch === 'function') p.catch(function() {});
                        } catch (_) {}
                    }
                    if (mode === 'fullscreen' && window.__miniccAutoPiP) {
                        var delays = [600, 180, 180, 250, 400];
                        attemptPiP(video, false);
                        var tryStep = function(idx) {
                            if (idx >= delays.length) {
                                setTimeout(function() {
                                    try {
                                        if (window.__miniccAutoPiP && video.webkitPresentationMode === 'fullscreen') {
                                            diag('auto_pip_failed');
                                        }
                                    } catch (_) {}
                                }, 600);
                                return;
                            }
                            setTimeout(function() {
                                try {
                                    if (!window.__miniccAutoPiP || video.webkitPresentationMode !== 'fullscreen') return;
                                    logEv('auto_retry', 'ms=' + delays[idx]);
                                    attemptPiP(video, false);
                                    tryStep(idx + 1);
                                } catch (_) {}
                            }, delays[idx]);
                        };
                        tryStep(0);
                    }
                } catch (_) {}
            }, { passive: true });
        }
        function scan() {
            try {
                var list = document.querySelectorAll('video');
                if (list.length > 0 && !frameReported) {
                    frameReported = true;
                    post({ type: 'frameReady', hasVideo: true, reason: 'scan' });
                }
                list.forEach(bindVideo);
            } catch (_) {}
        }
        post({ type: 'queryState' });
        scan();
        try {
            new MutationObserver(scan).observe(document.documentElement || document, { childList: true, subtree: true });
        } catch (_) {}
    })();
    """
}