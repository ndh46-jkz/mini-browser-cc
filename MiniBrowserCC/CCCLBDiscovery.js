// On-demand discovery in the selected WebView's isolated content world.
const root = globalThis;
function clear(snapshot) {
    if (!snapshot || snapshot !== root[snapshot.slot]) return;
    clearTimeout(snapshot.expiry);
    snapshot.cancelWait?.();
    stopObserving(snapshot);
    snapshot.restore?.();
    snapshot.entries = [];
    root[snapshot.slot] = null;
}
function stopObserving(snapshot) {
    for (const record of snapshot.observers?.values() ?? []) record.observer?.disconnect();
    snapshot.observers?.clear();
}
if (mode === 'clear') {
    for (const job of [root.mediaDiscoveryJob, root.mediaLinkJob]) {
        if (job?.token === token) clear(job);
    }
    return true;
}
if ((window !== window.top) !== (typeof embedded !== "undefined" && embedded)) return null;
const stamp = () => [location.href, history.length, window.navigation?.currentEntry?.key ?? null];
const identity = stamp();
const current = () => stamp().every((value, index) => value === identity[index]);
const href = identity[0];
const maxRows = 16;
const maxCandidates = 32;

function media(raw, base, type = '', attached = false) {
    if (!raw || raw.length > 4096) return null;
    try {
        const url = new URL(raw, base);
        if (!['https:', 'http:'].includes(url.protocol) || !url.hostname ||
            url.username || url.password || url.href.length > 4096) return null;
        const path = url.pathname.toLowerCase();
        const mime = type.split(';')[0].trim().toLowerCase();
        const kind = /\.m3u8(?:\/|$)/.test(path) || ['application/vnd.apple.mpegurl', 'application/x-mpegurl',
            'audio/mpegurl', 'audio/x-mpegurl'].includes(mime) ? 'HLS' :
            /\.mp4(?:\/|$)/.test(path) || mime === 'video/mp4' ? 'MP4' :
            attached || /\.(?:webm|m4v|mov|mp3|m4a|ogg|wav|mpd)$/.test(path) ? 'other' : '';
        const absolute = /^https?:\/\//i.test(raw) && raw === raw.trim() && !/[\u0000-\u001f\u007f]/.test(raw);
        return kind ? { url: absolute ? raw : url.href, kind } : null;
    } catch { return null; }
}

const initial = new WeakMap();
function remember(video, doc) {
    if (mode !== 'capture' || initial.has(video)) return;
    const sample = {};
    for (const [key, value] of Object.entries({
        paused: typeof video.paused === 'boolean' ? +video.paused : null,
        currentSrc: typeof video.currentSrc === 'string' ? +!!video.currentSrc : null,
        timeMs: video.currentTime * 1000, rateMilli: video.playbackRate * 1000,
        ready: video.readyState, network: video.networkState, buffered: video.buffered?.length,
        seekable: video.seekable?.length, pip: video.webkitPresentationMode != null ?
            +(video.webkitPresentationMode === 'picture-in-picture') :
            ('pictureInPictureElement' in doc ? +(doc.pictureInPictureElement === video) : null)
    })) if (Number.isFinite(value) && Number.isSafeInteger(Math.round(value))) sample[key] = Math.round(value);
    initial.set(video, sample);
}
function inspect(match, job) {
    const found = new Map();
    const restricted = new Set();
    let inspectedDocs = 0;
    const patterns = blockedPatterns.map(pattern => pattern.toLowerCase()).filter(Boolean);
    const visit = (doc, win, depth, chain) => {
        if (++inspectedDocs > 6) return;
        const base = doc.baseURI;
        const path = doc.URL;
        function add(raw, evidence, trust, node, type = '', attached = false, blocked = false, sourceNode = null) {
            if (match && evidence !== match.evidence) return;
            const value = media(raw, base, type, attached);
            if (!value) return;
            if (patterns.length) {
                const lowerURL = value.url.toLowerCase();
                if (patterns.some(pattern => lowerURL.includes(pattern))) return;
            }
            const duration = Number.isFinite(node?.duration) && node.duration > 0 ? node.duration : 0;
            const width = Math.min(16384, node?.videoWidth || 0), height = Math.min(16384, node?.videoHeight || 0);
            const live = node?.duration === Infinity;
            const capture = value.kind !== 'other' && !blocked && !live && evidence !== 'audio';
            const short = duration > 0 && duration < 20;
            const small = width > 0 && Math.max(width, height) < 400;
            const playing = evidence === 'currentSrc' && node?.paused === false && !node.ended &&
                !node.seeking && node.readyState >= 2 && !blocked;
            const score = (playing ? 95 : 0) + trust * 10 + Math.min(25, Math.log2(1 + width * height)) +
                Math.min(25, 5 * Math.log2(1 + duration)) + (value.kind === 'HLS' ? 8 : 0) -
                (short ? 65 : 0) - (small ? 55 : 0);
            const strong = evidence === 'direct' || (trust >= 10 && !short && !small);
            const candidate = { ...value, evidence, capture, playing, strong, score, duration, width, height,
                node, sourceNode, doc, path, chain };
            if (match) {
                if (value.url === match.url && value.kind === match.kind && capture &&
                    node === match.node?.deref() && sourceNode === (match.sourceNode?.deref() ?? null) &&
                    doc === match.doc.deref() && path === match.path && chain.length === match.chain.length &&
                    chain.every((frame, index) => frame === match.chain[index].deref())) found.set(value.url, candidate);
                return;
            }
            const previous = found.get(value.url);
            if (previous) {
                const knownKind = value.kind !== 'other';
                const previouslyKnown = previous.kind !== 'other';
                if ((previouslyKnown && !knownKind) || (knownKind === previouslyKnown && score <= previous.score)) return;
            }
            if (!previous && found.size === maxCandidates) {
                let worst;
                for (const item of found.values()) if (!worst || item.score < worst.score) worst = item;
                if (score <= worst.score) return;
                found.delete(worst.url);
            }
            found.set(value.url, candidate);
        }

        // WebKit may present a direct media document before exposing its generated video.
        if (!depth) add(href, 'direct', 11, undefined, directType || doc.contentType);
        const elements = doc.getElementsByTagName('video');
        const excluded = new Set();
        for (let i = 0; i < Math.min(elements.length, 64); i++) {
            const video = elements[i];
            remember(video, doc);
            const blocked = !!(video.srcObject || video.mediaKeys || video.duration === Infinity);
            const block = raw => {
                if (!blocked) return;
                const value = media(raw, base, '', true);
                if (value) {
                    excluded.add(value.url);
                    restricted.add(value.url);
                }
            };
            const src = video.getAttribute('src');
            block(video.currentSrc);
            block(src);
            add(video.currentSrc, 'currentSrc', 12, video, '', true, blocked);
            add(src, 'video', 10, video, '', true, blocked);
            for (let j = 0; j < Math.min(video.children.length, 12); j++) {
                const child = video.children[j];
                if (child.localName !== 'source') continue;
                const raw = child.getAttribute('src');
                block(raw);
                add(raw, 'source', 10, video, child.type, true, blocked, child);
            }
        }
        const audios = doc.getElementsByTagName('audio');
        for (let i = 0; i < Math.min(audios.length, 16); i++) {
            const audio = audios[i];
            add(audio.currentSrc || audio.getAttribute('src'), 'audio', 8, audio, '', true);
            for (let j = 0; j < Math.min(audio.children.length, 8); j++) {
                const child = audio.children[j];
                if (child.localName === 'source') add(child.getAttribute('src'), 'audio', 8, audio, child.type, true, false, child);
            }
        }
        const frames = doc.getElementsByTagName('iframe');
        for (let i = 0; depth < 2 && i < Math.min(frames.length, 8) && inspectedDocs < 6; i++) {
            const frame = frames[i];
            const child = frame.contentDocument;
            add(frame.getAttribute('src') || frame.getAttribute('data-src'), 'iframe', 7, frame);
            if (child && child !== doc) visit(child, frame.contentWindow, depth + 1, [...chain, frame]);
        }
        // Fetch/XHR are reported by WebKit as resource initiators. Subscribe
        // only while this explicit scan runs, without replacing page APIs.
        const performance = win?.performance;
        let record = job?.observers.get(doc);
        if (job && !record && job.observers.size < 6 && win?.PerformanceObserver) {
            record = { recent: [] };
            const observed = record;
            try {
                observed.observer = new win.PerformanceObserver(list => {
                    for (const item of list.getEntries().slice(-64)) {
                        if (item.entryType === 'resource') observed.recent.push(item);
                    }
                    observed.recent = observed.recent.slice(-64);
                });
                observed.observer.observe({ type: 'resource' });
            } catch { observed.observer?.disconnect(); }
            job.observers.set(doc, record);
        }
        const timing = performance?.getEntriesByType('resource')?.slice(-128) ?? [];
        for (const item of [...timing, ...(record?.recent ?? [])].reverse()) {
            const network = ['fetch', 'xmlhttprequest'].includes(item.initiatorType);
            if ((!item.responseStatus || item.responseStatus < 400) && !excluded.has(item.name))
                add(item.name, network ? 'network' : 'timing', network ? 6 : 5, undefined, item.contentType || '');
        }
        // A completed request observed in this exact document can outlive
        // the page's timing buffer. The snapshot retains only the selected URL.
        if (mode === 'confirm' && match && (match.evidence === 'network' || match.evidence === 'timing') && !excluded.has(match.url))
            add(match.url, match.evidence, 5, undefined, match.kind === 'HLS' ? 'application/x-mpegurl' : 'video/mp4');

        // Serialized outerHTML can allocate the entire DOM. Inspect bounded HTML
        // attributes and inline script text, without executing page code.
        const walker = doc.createTreeWalker(doc, 1);
        let node;
        const deep = mode !== "links" && typeof activeScan !== "undefined" && activeScan;
        let budget = deep ? 512_000 : 96_000;
        for (let i = 0; i < (deep ? 1600 : 240) && budget > 0 && (node = walker.nextNode()); i++) {
            if (['VIDEO', 'AUDIO', 'SOURCE', 'IFRAME'].includes(node.tagName)) continue;
            const scan = raw => {
                if (!raw || budget <= 0) return;
                const text = raw.slice(0, Math.min(budget, deep ? 131_072 : 16_384)).replace(/\\\//g, '/').replace(/&amp;/gi, '&');
                budget -= text.length;
                if (!/\.(?:mp4|m3u8|webm|m4v|mov|mp3|m4a|ogg|wav|mpd)/i.test(text)) return;
                let count = 0;
                for (const hit of text.matchAll(/[^\s<>"'`\\]+/g)) {
                    let raw = hit[0];
                    if (raw.length > 4096 || !/\.(?:mp4|m3u8|webm|m4v|mov|mp3|m4a|ogg|wav|mpd)/i.test(raw)) continue;
                    // JSON strings and attributes already have a boundary. Also
                    // accept an absolute URL in an unquoted assignment or CSS value.
                    const absolute = raw.search(/https?:\/\//i);
                    if (absolute > 0 && /^[\w.:=({[,;]+$/.test(raw.slice(0, absolute))) raw = raw.slice(absolute);
                    const value = media(raw, base) ?? media(raw.replace(/[);,]+$/, ''), base);
                    if (!value || excluded.has(value.url)) continue;
                    add(value.url, 'html', 3);
                    if (++count >= 16) break;
                }
            };
            for (let j = 0; j < Math.min(node.attributes.length, 12); j++) scan(node.attributes[j].value);
            const textNode = node.firstChild;
            if (node.tagName === 'SCRIPT' && textNode?.nodeType === 3)
                scan(textNode.substringData(0, Math.min(budget, deep ? 131_072 : 16_384)));
        }
    };
    visit(document, window, 0, []);
    for (const url of restricted) {
        const candidate = found.get(url);
        if (candidate) candidate.capture = false;
    }
    return [...found.values()].sort((a, b) => b.score - a.score).slice(0, maxRows);
}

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

if (mode === 'confirm' || mode === 'download') {
    const snapshot = mode === 'download' ? root.mediaLinkJob : root.mediaDiscoveryJob;
    if (!snapshot || snapshot.token !== token) return null;
    const entry = snapshot.entries[selection];
    const valid = snapshot.identity.every((value, index) => value === identity[index]);
    if (mode === 'confirm') clear(snapshot);
    if (!valid || !entry || !entry.capture) return null;
    const [candidate] = inspect(entry);
    if (!candidate?.capture) return null;
    // A sandboxed frame may have an HTTPS location but an opaque security origin.
    let documentURL = '';
    try {
        const origin = candidate.doc.defaultView.origin;
        if (origin !== 'null' && new URL(candidate.path).origin === origin)
            documentURL = candidate.path;
    } catch {}
    return { href, url: candidate.url, kind: candidate.kind, documentURL };
}

const slot = mode === 'capture' ? 'mediaDiscoveryJob' : 'mediaLinkJob';
clear(root[slot]);
const snapshot = { slot, token, identity, entries: [], expiry: null, cancelWait: null, observers: new Map() };
root[slot] = snapshot;
snapshot.expiry = setTimeout(() => clear(snapshot), mode === 'capture' ? 305_000 : 120_000);
let entries = inspect(undefined, snapshot);
let activation = 'off';
if (mode === 'capture' && typeof activeScan !== 'undefined' && activeScan) {
    activation = 'skipped';
    const player = Array.prototype.slice.call(document.getElementsByTagName('video'), 0, 16).find(v =>
        v.paused && !v.ended && !v.mediaKeys && !v.srcObject && !v.seeking &&
        v.webkitPresentationMode !== 'picture-in-picture' && v !== document.pictureInPictureElement);
    if (player && !document.pictureInPictureElement) {
        const muted = player.muted, inline = player.playsInline;
        snapshot.restore = () => {
            snapshot.restore = null;
            player.pause();
            player.muted = muted;
            player.playsInline = inline;
        };
        player.muted = player.playsInline = true;
        activation = 'requested';
        try { player.play().then(() => { activation = 'played'; }, () => { activation = 'rejected'; }); }
        catch { activation = 'rejected'; }
    }
}
if (snapshot.restore || !entries.some(entry => entry.evidence === 'direct' && entry.capture)) {
    // Give the existing player a short settle window, even if a preliminary
    // candidate exists. Only weak or empty results need the later retry.
    for (const delay of [snapshot.restore ? 550 : 350, 1_250]) {
        await new Promise(resolve => {
            const timer = setTimeout(resolve, delay);
            snapshot.cancelWait = () => { clearTimeout(timer); resolve(); };
        });
        if (!current() || root[slot] !== snapshot) {
            clear(snapshot);
            return null;
        }
        try { entries = inspect(undefined, snapshot); }
        finally { snapshot.restore?.(); }
        if (entries.some(entry => entry.capture && entry.strong)) break;
    }
}
stopObserving(snapshot);
const counts = {};
for (const { evidence } of entries) counts[evidence] = (counts[evidence] ?? 0) + 1;
if (mode === 'links') {
    snapshot.cancelWait = null;
    snapshot.entries = entries.map(({ node, sourceNode, doc, chain, ...entry }) => ({
        ...entry, node: node ? new WeakRef(node) : null, sourceNode: sourceNode ? new WeakRef(sourceNode) : null,
        doc: new WeakRef(doc), chain: chain.map(frame => new WeakRef(frame))
    }));
    return { href, counts, urls: entries.map(entry => entry.url),
        scores: entries.map(entry => Math.round(entry.score)), playing: entries.map(entry => +entry.playing) };
}
const capturable = entries.filter(entry => entry.capture);
if (!capturable.length) {
    clear(snapshot);
    return { href, counts, activation, status: document.readyState === 'loading' ? 'pending' : 'unsupported' };
}
snapshot.cancelWait = null;
snapshot.entries = capturable.map(({ node, sourceNode, doc, chain, ...entry }) => ({
    ...entry, node: node ? new WeakRef(node) : null, sourceNode: sourceNode ? new WeakRef(sourceNode) : null,
    doc: new WeakRef(doc), chain: chain.map(frame => new WeakRef(frame))
}));
return { href, counts, activation, rows: capturable.map(({ kind, duration, width, height, evidence, url, chain, node }, index) => ({
    initial: initial.get(node) ?? null, nested: chain.length > 0, previous: typeof previousURL !== 'undefined' && previousURL === url,
    index, kind, duration, width, height, evidence
})) };
