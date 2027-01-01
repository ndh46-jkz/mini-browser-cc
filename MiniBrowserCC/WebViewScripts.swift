// MiniCC — WebViewScripts.swift (extracted verbatim from WebViewPool.swift)
import Foundation

enum WebViewScripts {
    static let imgTrackerJS = """
    (function() {
        if (window.__miniccImageAtGesture) return;
        var token = Array.from(crypto.getRandomValues(new Uint32Array(4))).join('-');
        var gesture = null;
        var sequence = 0;
        function remember(event) {
            var touch = event.touches && event.touches[0];
            var point = touch || event;
            var path = event.composedPath ? event.composedPath() : [event.target];
            var image = path.find(function(node) { return node && node.localName === 'img'; });
            // WebKit can retarget the gesture to a wrapper. Hit-test only the
            // top element at that point so overlays don't expose obscured images.
            if (!image && Number.isFinite(point.clientX) && Number.isFinite(point.clientY)) {
                var hit = document.elementFromPoint(point.clientX, point.clientY);
                image = hit && hit.closest ? hit.closest('img') : null;
            }
            gesture = { image: image, at: performance.now(), token: token + ':' + (++sequence) };
            try { window.webkit.messageHandlers.miniccImageGesture.postMessage(gesture.token); } catch (_) {}
        }
        window.__miniccImageAtGesture = function() {
            if (!gesture || performance.now() - gesture.at > 3000) return null;
            var image = gesture.image;
            if (!image || !image.isConnected) return null;
            var source = image.currentSrc || image.src || '';
            if (!/^https?:[/][/]/i.test(source)) return null;
            var anchor = image.closest('a[href]');
            return { token: gesture.token, src: source, link: anchor ? anchor.href : '' };
        };
        document.addEventListener('touchstart', remember, { passive: true, capture: true });
        document.addEventListener('contextmenu', remember, { passive: true, capture: true });
        window.addEventListener('pagehide', function() { gesture = null; });
    })();
    """

    static let transientLinkIntentJS = """
        if (window === window.top) {
            document.addEventListener('click', function(event) {
                if (!event.isTrusted || event.button !== 0) return;
                var path = event.composedPath ? event.composedPath() : [event.target];
                var anchor = path.find(function(node) { return node && node.localName === 'a' && node.href; });
                if (!anchor || anchor.hasAttribute('download') || !/^https?:[/][/]/i.test(anchor.href)) return;
                try { window.webkit.messageHandlers.miniccImageGesture.postMessage({ trustedLink: anchor.href }); } catch (_) {}
            }, { passive: true, capture: true });
        }
    """

    static let autoPiPJS = """
    (function() {
        if (window.__miniccAutoPiPInstalled) return;
        window.__miniccAutoPiPInstalled = true;
        window.__miniccAutoPiP = false;
        window.__miniccPiPSpeed2x = false;
        var lastDiagTs = 0;
        var frameReported = false;
        var documentToken = crypto.randomUUID ? crypto.randomUUID() :
            Array.from(crypto.getRandomValues(new Uint32Array(4))).join('-');
        var videos = new WeakMap();
        var nextVideo = 0;
        var activeVideo = null;
        var documentActive = true;
        window.__miniccPiPOwner = function() {
            return documentActive && activeVideo !== null ? documentToken + ':' + activeVideo : '';
        };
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
            bindVideo(v);
            attemptPiP(v, true);
            return "ok";
        };
        function bindVideo(video) {
            if (!video || videos.has(video)) return;
            var token = ++nextVideo;
            videos.set(video, token);
            if (!frameReported) {
                frameReported = true;
                post({ type: 'queryState' });
            }
            function reportCandidate(reason) {
                var box = video.getBoundingClientRect?.();
                var area = box ? Math.min(1000000, box.width * box.height) : 0;
                post({type:'frameReady', hasVideo:true, reason:reason, documentToken:documentToken,
                      score:Math.round(area) + (video.readyState ? 200000 : 0) + (!video.paused ? 100000 : 0)});
            }
            if (token <= 32) {
                reportCandidate('scan');
                video.addEventListener('loadedmetadata', function() { reportCandidate('scan'); }, { passive:true });
            }
            var retryTimer;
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
                reportCandidate('play');
                reportVideoNet(true, false);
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
            }, { passive: true });
            video.addEventListener('ended', function() {
                video.__miniccWasPlaying = false;
                reportVideoNet(false, false);
            }, { passive: true });
            function changedMode() {
                try {
                    var prevMode = video.__miniccLastMode || 'inline';
                    var mode = document.pictureInPictureElement === video ? 'picture-in-picture' : video.webkitPresentationMode || 'inline';
                    video.__miniccLastMode = mode;
                    clearTimeout(retryTimer);
                    if (mode === 'picture-in-picture') {
                        activeVideo = token;
                        post({ type: 'pipState', active: true, documentToken: documentToken, videoToken: token });
                    } else if (prevMode === 'picture-in-picture') {
                        if (activeVideo === token) activeVideo = null;
                        post({ type: 'pipState', active: false, documentToken: documentToken, videoToken: token });
                    }
                    if (mode === 'picture-in-picture' && window.__miniccPiPSpeed2x) {
                        try {
                            if (video.__miniccPrevRate === undefined) {
                                video.__miniccPrevRate = { actual: video.playbackRate, preferred: video.defaultPlaybackRate };
                            }
                            video.defaultPlaybackRate = 2.0;
                            video.playbackRate = 2.0;
                        } catch (_) {}
                    } else if (prevMode === 'picture-in-picture' && mode !== 'picture-in-picture' && video.__miniccPrevRate !== undefined) {
                        try {
                            var prevRate = video.__miniccPrevRate;
                            video.__miniccPrevRate = undefined;
                            video.defaultPlaybackRate = prevRate.preferred;
                            video.playbackRate = prevRate.actual;
                        } catch (_) {}
                    }
                    if (mode === 'picture-in-picture' && prevMode === 'fullscreen' && video.__miniccWasPlaying && video.paused && !video.ended) {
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
                                retryTimer = setTimeout(function() {
                                    try {
                                        if (documentActive && video.isConnected && window.__miniccAutoPiP && video.webkitPresentationMode === 'fullscreen') {
                                            diag('auto_pip_failed');
                                        }
                                    } catch (_) {}
                                }, 600);
                                return;
                            }
                            retryTimer = setTimeout(function() {
                                try {
                                    if (!documentActive || !video.isConnected || !window.__miniccAutoPiP || video.webkitPresentationMode !== 'fullscreen') return;
                                    attemptPiP(video, false);
                                    tryStep(idx + 1);
                                } catch (_) {}
                            }, delays[idx]);
                        };
                        tryStep(0);
                    }
                } catch (_) {}
            }
            for (const event of ['webkitpresentationmodechanged','enterpictureinpicture','leavepictureinpicture'])
                video.addEventListener(event, changedMode, { passive: true });
        }
        // Capture play even before an observer delivery binds a newly inserted video.
        document.addEventListener('play', function(event) {
            var video = event.target;
            if (video && video.localName === 'video') bindVideo(video);
        }, true);
        document.querySelectorAll('video').forEach(bindVideo);
        try {
            new MutationObserver(function(records) {
                var added = new Set();
                records.forEach(function(record) {
                    record.addedNodes.forEach(function(node) {
                        if (node.nodeType === 1 && node.isConnected) added.add(node);
                    });
                });
                added.forEach(function(node) {
                    if (node.localName === 'video') bindVideo(node);
                    if (node.firstElementChild) node.querySelectorAll('video').forEach(bindVideo);
                });
            }).observe(document.documentElement || document, { childList: true, subtree: true });
        } catch (_) {}
        window.addEventListener('pagehide', function() {
            documentActive = false;
            if (activeVideo !== null) {
                post({ type: 'pipState', active: false, documentToken: documentToken, videoToken: activeVideo });
            }
        });
        window.addEventListener('pageshow', function(event) {
            documentActive = true;
            if (event.persisted && frameReported) post({ type: 'queryState' });
        });
    })();
    """
}