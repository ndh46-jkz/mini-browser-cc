// Runs on demand in the browser main frame's separate content world.
if (window !== window.top || document.readyState !== 'complete') return null;
const videos = document.getElementsByTagName('video');
const href = location.href;
const historyLength = history.length;
const navigationKey = window.navigation?.currentEntry?.key ?? null;
const maxVideos = 16;

function locator(video) {
    if (video.srcObject || video.mediaKeys) return null;
    let raw = video.currentSrc || video.getAttribute('src');
    let type = '';
    if (!raw) {
        const children = video.children;
        if (children.length > 8) return null;
        const sources = Array.from(children).filter(node => node.localName === 'source');
        if (sources.length !== 1) return null;
        raw = sources[0].getAttribute('src');
        type = sources[0].type.split(';')[0].trim().toLowerCase();
    }
    if (!raw) return null;
    try {
        const url = new URL(raw, document.baseURI);
        if (!['https:', 'http:'].includes(url.protocol) || url.username || url.password ||
            url.href.includes('?') || url.href.includes('#') || url.href.length > 4096) return null;
        const path = url.pathname.toLowerCase();
        if (/\.m3u8(?:\/|$)/.test(path) || ['application/vnd.apple.mpegurl', 'application/x-mpegurl'].includes(type))
            return { url: url.href, kind: 'HLS' };
        if (/\.mp4(?:\/|$)/.test(path) || type === 'video/mp4') return { url: url.href, kind: 'MP4' };
    } catch {}
    return null;
}

if (selection === -1) {
    globalThis.ccclbSnapshot = null;
    if (videos.length > maxVideos) return { href, tooMany: true };
    const entries = Array.from(videos, (video, index) => {
        const media = locator(video);
        return {
            element: new WeakRef(video),
            media,
            row: {
                index, kind: media?.kind || '',
                duration: Number.isFinite(video.duration) && video.duration > 0 ? video.duration : 0,
                width: video.videoWidth, height: video.videoHeight
            }
        };
    });
    globalThis.ccclbSnapshot = { token, href, historyLength, navigationKey, entries };
    return { href, rows: entries.map(entry => entry.row), hasFrames: document.getElementsByTagName('iframe').length > 0 };
}

const snapshot = globalThis.ccclbSnapshot;
globalThis.ccclbSnapshot = null;
if (!snapshot || snapshot.token !== token || snapshot.href !== href ||
    historyLength !== snapshot.historyLength || navigationKey !== snapshot.navigationKey ||
    videos.length !== snapshot.entries.length) return null;
const entry = snapshot.entries[selection];
const video = entry?.element.deref();
if (!video || video !== videos[selection]) return null;
const media = locator(video);
if (!media || media.url !== entry.media?.url || media.kind !== entry.media?.kind) return null;
return { href, url: media.url, kind: media.kind };
