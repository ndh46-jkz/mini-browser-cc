// Native polls only while this explicit hidden request owns a mounted
// WebView. Separate play and PiP calls retain WebKit's evaluation gesture.
if (mode === 'quick') {
    const clock = performance.now();
    const old = root.miniQuick;
    let q = old?.token === token ? old : (root.miniQuick = { token, began: clock });
    if (q.sent) return 'sent';
    if (!q.started) {
        const choices = inspect().filter(c => c.evidence === 'currentSrc' && c.node?.isConnected &&
            !c.node.mediaKeys && !c.node.srcObject && !c.node.ended && !c.node.hasAttribute('data-minicc-blocked-video'));
        const best = choices[0];
        // A blob player has no transferable URL but PiP can use its live element.
        const blob = Array.from(document.getElementsByTagName('video')).slice(0, 16).find(v =>
            v.currentSrc?.startsWith('blob:') && !v.mediaKeys && !v.srcObject && !v.ended && !v.paused);
        const v = blob || best?.node;
        if (!v) return 'wait';
        if (v !== q.v || q.src !== v.currentSrc) {
            q.v = v; q.src = v.currentSrc; q.stable = clock;
            return 'settle';
        }
        const short = v.duration > 0 && v.duration <= 20;
        if (clock - q.stable < (short ? 3400 : 900) || !q.src) return 'settle';
        q.started = clock;
        q.at = v.currentTime;
        q.last = clock;
        q.inline = v.playsInline;
        v.playsInline = true;
        if (v.paused) {
            q.initiated = true;
            try { v.play().catch(() => { q.denied = true; }); } catch { q.denied = true; }
        }
        return 'play';
    }
    const v = q.v;
    if (!v?.isConnected || v.currentSrc !== q.src || v.mediaKeys || v.srcObject ||
        v.hasAttribute('data-minicc-blocked-video') || v.ended) return 'changed';
    if (q.denied || (v.paused && clock - q.started > 1500)) return 'denied';
    if (v.paused || v.seeking) return 'wait';
    if (v.readyState >= 3 && v.videoWidth && v.currentTime > q.at + 0.18) {
        if (!v.webkitSupportsPresentationMode?.('picture-in-picture')) return 'denied';
        q.sent = true;
        try { v.webkitSetPresentationMode('picture-in-picture'); return 'sent'; }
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
        if (q.v?.currentSrc === q.src && q.started && q.v.webkitPresentationMode !== 'picture-in-picture') {
            if (q.initiated) q.v.pause();
            q.v.playsInline = q.inline;
        }
        delete root.miniQuick;
    }
    return true;
}
