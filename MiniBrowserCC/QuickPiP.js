// Native polls only while this explicit hidden request owns a mounted
// WebView. Separate play and PiP calls retain WebKit's evaluation gesture.
if (mode === 'quick') {
    const clock = performance.now();
    const old = root.miniQuick;
    let q = old?.token === token ? old : (root.miniQuick = { token, began: clock });
    if (q.sent) {
        if (!q.v.isConnected || q.v.ended || q.v.currentSrc !== q.src) return "changed";
        if (q.v.webkitPresentationMode === 'picture-in-picture' || document.pictureInPictureElement === q.v)
            return 'sent';
        if (q.denied || clock - q.sent > 2500) {
            if (q.standard || !q.v.requestPictureInPicture) return 'denied';
            q.standard = true;
            q.denied = false;
            q.sent = clock;
            try { q.v.requestPictureInPicture().catch(() => { q.denied = true; }); }
            catch { return 'denied'; }
        }
        return 'sent';
    }
    if (!q.started) {
        const usable = v => v?.isConnected && !v.mediaKeys && !v.srcObject && !v.ended &&
            !v.hasAttribute('data-minicc-blocked-video');
        // With gesture-gated loading WebKit can leave currentSrc empty until
        // play(). Use a declared source to start, never as proof of readiness.
        const choices = inspect().filter(c => usable(c.node) &&
            (c.node.currentSrc ? c.node.currentSrc === new URL(c.url).href :
                c.evidence === 'video' || c.evidence === 'source'));
        const score = v => {
            const box = v.getBoundingClientRect?.();
            return Math.min(1000000, box ? box.width * box.height : 0) +
                (v.readyState ? 200000 : 0) + (!v.paused ? 100000 : 0);
        };
        const best = choices.sort((a,b) => score(b.node) - score(a.node) || b.score - a.score)[0];
        const blob = Array.from(document.getElementsByTagName('video')).slice(0, 32).filter(v =>
            v.currentSrc?.startsWith('blob:') && usable(v) && !blockedPatterns.some(p => p && v.currentSrc.toLowerCase().includes(p.toLowerCase())))
            .sort((a,b) => score(b) - score(a))[0];
        const v = blob && (!best || score(blob) >= score(best.node)) ? blob : best?.node;
        if (!v) { q.v = null; return 'wait'; }
        const src = v.currentSrc || new URL(best.url).href;
        if (v !== q.v || q.src !== src) {
            q.v = v; q.src = src; q.stable = clock;
            return 'settle';
        }
        const short = v.duration > 0 && v.duration <= 20;
        if (clock - q.stable < (short ? 3400 : 900) || !q.src) return 'settle';
        q.started = clock;
        q.activating = !v.currentSrc;
        q.declared = v.getAttribute('src');
        q.at = v.currentTime;
        q.last = clock;
        q.inline = v.playsInline;
        v.playsInline = true;
        if (v.paused) {
            q.initiated = true;
            try {
                if (q.activating && v.networkState === 0) v.load();
                v.play().catch(() => { q.denied = true; });
            } catch { q.denied = true; }
        }
        return 'play';
    }
    const v = q.v;
    if (!v?.isConnected || v.mediaKeys || v.srcObject ||
        v.hasAttribute('data-minicc-blocked-video') || v.ended) return 'changed';
    if (q.denied || (v.paused && clock - q.started > 5500)) return 'denied';
    if (v.paused && !q.replayed && clock - q.started > 1800) {
        q.replayed = true;
        try { v.play().catch(() => { q.denied = true; }); } catch { return 'denied'; }
    }
    if (clock - q.started > 9000) return 'changed';
    if (!v.currentSrc && q.activating && v.getAttribute('src') === q.declared) return 'wait';
    if (v.currentSrc !== q.src) return 'changed';
    q.activating = false;
    if (v.paused || v.seeking) return 'wait';
    if (v.readyState >= 2 && (v.videoWidth || v.currentTime > q.at) &&
        (v.currentTime > q.at || clock - q.started > 1200)) {
        q.sent = clock;
        try {
            if (v.webkitSupportsPresentationMode?.('picture-in-picture')) {
                v.webkitSetPresentationMode('picture-in-picture');
                return 'sent';
            }
        } catch {}
        if (!v.requestPictureInPicture) return 'denied';
        q.standard = true;
        try { v.requestPictureInPicture().catch(() => { q.denied = true; }); return 'sent'; }
        catch { return 'denied'; }
    }
    // One seek to the exact position, only if still in a buffered timeline.
    if (!q.recovered && clock - q.last > 4000 && v.readyState < 3) {
        for (let i = 0; i < v.seekable.length; i++) {
            if (v.seekable.start(i) <= v.currentTime && v.currentTime < v.seekable.end(i)) {
                q.recovered = true;
                q.at = v.currentTime;
                v.currentTime = q.at;
                break;
            }
        }
    }
    return 'wait';
}
if (mode === 'stopQuick') {
    const q = root.miniQuick;
    if (q?.token === token) {
        if (q.started && (q.v.currentSrc === q.src ||
            (q.activating && !q.v.currentSrc && q.v.getAttribute('src') === q.declared)) &&
            q.v.webkitPresentationMode !== 'picture-in-picture' && document.pictureInPictureElement !== q.v) {
            if (q.initiated) q.v.pause();
            q.v.playsInline = q.inline;
        }
        delete root.miniQuick;
    }
    return true;
}
