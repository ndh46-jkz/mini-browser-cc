// Runs the bundled scripts with deterministic media, DOM, canvas and clock doubles.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const read = name => fs.readFileSync(`MiniBrowserCC/${name}.js`, 'utf8');

// Integration source contracts. Device tests exercise the real delegates and views.
const swift = name => fs.readFileSync(`MiniBrowserCC/${name}.swift`, 'utf8');
const workerSource = swift('CCCLBWorker');
assert.match(workerSource, /websiteDataStore = \.nonPersistent\(\)/);
assert.match(workerSource, /mediaTypesRequiringUserActionForPlayback = \[\]/);
assert.match(workerSource, /removeScriptMessageHandler/);
assert.match(workerSource, /milliseconds\(500\)/);
assert.match(workerSource, /webView\?\.removeFromSuperview\(\)/);
assert.match(workerSource, /self\.sameOriginBase = origin/);
assert.match(swift("CCCLBLab"), /ccclb-hls-1\.7\.5/);
assert.match(workerSource, /blob:; connect-src https: http:/);
assert.match(workerSource, /!retriedContext, event != nil, !beganCapture, !sawMetadata/);
assert.doesNotMatch(workerSource, /BridgeManager|KeychainStore|WebViewPool|loadFileURL/);
assert.deepEqual([...workerSource.matchAll(/URLRequest\(url: ([^,)]+)/g)].map(match => match[1]), ['url']);
assert.match(workerSource, /URL\(string: root \+ route\)/);
assert.match(swift('CCCLBLoopbackServer'), /requiredLocalEndpoint = \.hostPort\(host: "127\.0\.0\.1", port: \.any\)/);
assert.doesNotMatch(read('CCCLBDiscovery'), /currentTime\s*(?:[+*/-]?=|\+\+|--)|fetch\(|XMLHttpRequest|document\.cookie/);
for (const name of ['CCCLBController', 'CCCLBSource', 'CCCLBWorkspaceView']) {
    assert.doesNotMatch(swift(name), /saveResource|saveEntry|openNewTab|objectWillChange/);
}
assert.match(swift('TabWebCoordinator'), /finishedPageEpoch == pageEpoch\.value/);
assert.match(swift('TabWebCoordinator'), /committedNavigation === navigation/);
assert.match(swift('CCCLBController'), /source\.releaseAuthority\(\)/);
assert.match(swift('CCCLBController'), /source\.discardDiscovery\(ticket: ticket\)/);
assert.match(swift('CCCLBController'), /store\.saveVault\(vaultIntent, capture: preview\.makeCapture/);
assert.match(swift('CCCLBController'), /input\.allowsSavingPage/);
assert.match(swift('CCCLBSource'), /sourcePage: current\.pageURL[\s\S]*mediaURL: current\.pageURL\.rawValue[\s\S]*allowsSavingPage: true/);
assert.match(swift('TabWebCoordinator'), /responseLocation\(url\) == mediaResponse\.location/);
assert.match(swift('TabWebCoordinator'), /provisionalNavigation == nil && \(finished \|\| direct \|\| committedMediaURL\)/);
assert.doesNotMatch(swift('ContentView'), /pendingMediaURLs\.append/);
assert.match(swift('PersonalToolsSheet'), /didReceiveMemoryWarningNotification[\s\S]*cancel\(\.memory\)/);
assert.match(swift('PersonalToolsSheet'), /didEnterBackgroundNotification[\s\S]*backgroundAt = ProcessInfo/);
assert.match(swift('CCCLBSource'), /mountedView\(source\.tabID\) === view/);
assert.match(swift('CCCLBSource'), /self\.currentSource\(\), source\.matches\(current\)/);
assert.match(swift('WebController'), /evaluateJavaScript\(MediaDiscovery\.lightweightDOM\)/);
assert.match(swift('CCCLBSource'), /MediaDiscovery\.read\(in: view, mode: selection == -1 \? "capture" : "confirm"/);

assert.match(swift('CCCLBController'), /systemUptime - backgroundAt > 5/);
assert.doesNotMatch(swift('CCCLBWorkspaceView'), /cancel\(\.background\)|Xuất TRACE/);
assert.match(workerSource, /"loadMs": 10000/);
assert.match(read('CCCLBCapture'), /capture\(target, Math.min\(deadline, now\(\) \+ 9_000\)/);
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const discovery = new AsyncFunction('mode', 'directType', 'token', 'selection', 'blockedPatterns', 'embedded', 'activeScan', 'previousURL', 'allowReuse', read('CCCLBDiscovery'));
const ready = 'https://source.example/Page?v=%2f&z=1#Exact';
const media = 'https://media.example/';
function video(raw, options = {}) {
    return { currentSrc: raw, duration: 240, videoWidth: 640, videoHeight: 360,
        getAttribute: () => null, children: [], ...options };
}
function doc(url, { videos = [], frames = [], audio = [], html = [], readyState = 'interactive' } = {}) {
    return {
        URL: url, baseURI: url, contentType: 'text/html', readyState,
        getElementsByTagName: tag => ({ video: videos, iframe: frames, audio })[tag] ?? [],
        createTreeWalker() { let i = 0; return { nextNode: () => html[i++] }; }
    };
}
const run = (mode, token, selection = -1, directType = '', patterns = []) =>
    discovery(mode, directType, token, selection, patterns);
function showDocument(document, resources = []) {
    global.location = { href: document.URL };
    global.history = { length: 1 };
    global.window = { navigation: { currentEntry: { key: 'main-entry' } },
        performance: { getEntriesByType: () => resources } };
    window.top = window;
    global.document = document;
}
async function discoveryFixtures() {
    const chosen = media + 'probe.m3u8/?a=%2f';
    let plays = 0;
    const probe = video('', {
        muted: false, playsInline: false, paused: true,
        play() { plays++; this.currentSrc = chosen; this.paused = false; return Promise.resolve(); },
        pause() { this.paused = true; }
    });
    showDocument(doc(ready, { videos: [probe] }));
    document.defaultView = { origin: new URL(ready).origin };
    const active = await discovery('capture', '', 'active', -1, [], false, true, chosen);
    assert.equal(active.activation, 'played');
    assert.equal(active.rows[0].initial.paused, 1);
    assert.equal(active.rows[0].initial.currentSrc, 0);
    assert(!('rateMilli' in active.rows[0].initial));
    assert(active.rows[0].previous && probe.paused && !probe.muted && !probe.playsInline);
    assert.equal(await discovery('compare', '', '', -1, [], false, false, chosen), 'same');
    probe.currentSrc = media + 'next.mp4';
    assert.equal(await discovery('compare', '', '', -1, [], false, false, chosen), 'changed');
    probe.currentSrc = chosen;
    const confirmed = await run('confirm', 'active', 0);
    assert.equal(confirmed.documentURL, ready);
    assert.equal(confirmed.url, chosen);
    document.defaultView.origin = 'null';
    const passive = await discovery('capture', '', 'passive', -1, [], false, false, chosen.replace('%2f','%2F'));
    assert(!passive.rows[0].previous);
    assert.equal(plays, 1);
    assert.equal((await run('confirm', 'passive', 0)).documentURL, '');
    const during = discovery('capture', '', 'stop', -1, [], false, true, '');
    await run('clear', 'stop');
    assert.equal(await during, null);
    assert(probe.paused && !probe.muted && !probe.playsInline);
    const networkURL = media + 'stream?x=%2F&y=hello%20world#exact';
    const abortedURL = media + 'expired.m3u8?x=%2F';
    const requests = [];
    let callback, disconnected = 0;
    showDocument(doc(ready), requests);
    window.PerformanceObserver = class {
        constructor(cb) { callback = cb; }
        observe(options) { assert.equal(options.type, 'resource'); }
        disconnect() { disconnected++; }
    };
    const pending = run('capture', 'observed');
    callback({ getEntries: () => [
        { entryType: 'resource', initiatorType: 'fetch', name: networkURL, contentType: 'application/x-mpegurl' },
        { entryType: 'resource', initiatorType: 'xmlhttprequest', name: abortedURL, responseStatus: 403 }
    ] });
    const network = await pending;
    assert.deepEqual(network.rows.map(row => row.evidence), ['network']);
    assert.equal(disconnected, 1);
    // WebKit's resource buffer can drop the entry after discovery.
    assert.equal((await run('confirm', 'observed', 0)).url, networkURL);
    showDocument(doc(ready, { videos: [video(media + 'frame.mp4')] }));
    window.top = {};
    assert.equal(await run('capture', 'main-only'), null);
    const frameReply = await discovery('capture', '', 'frame-scan', -1, [], true);
    assert.equal(frameReply.rows[0].kind, 'MP4');
    assert.equal((await discovery('confirm', '', 'frame-scan', 0, [], true)).url, media + 'frame.mp4');

    const direct = media + 'fixture.mp4?sig=a%2Bb&expires=1#t=0';
    showDocument(doc(direct, { readyState: 'loading' }));
    let result = await run('capture', 'direct');
    assert.equal(result.rows[0].evidence, 'direct');
    assert.equal((await run('confirm', 'direct', 0)).url, direct);
    assert.equal(await run('confirm', 'direct', 0), null);
    const extensionless = media + 'signed?token=short-lived';
    showDocument(doc(extensionless, { readyState: 'loading', videos: [video(extensionless)] }));
    result = await run('capture', 'mime', -1, 'video/mp4');
    assert.equal(result.rows[0].kind, 'MP4');
    assert.equal((await run('confirm', 'mime', 0, 'video/mp4')).url, extensionless);

    const hls = media + 'master.m3u8?sig=a%2Bb#valid';
    const mp4 = media + 'main.mp4';
    const iframe = media + 'embedded.mp4';
    const hiddenHLS = media + 'hidden.m3u8?a=1&b=2';
    const fromHTML = media + 'from-html.mp4?a=1&b=2#t=1';
    const audioURL = media + 'clip.mp3';
    const protectedURL = media + 'protected.mp4';
    const ads = Array.from({ length: 24 }, (_, i) => video(media + 'ad' + i + '.mp4',
        { duration: 8, videoWidth: 320, videoHeight: 200 }));
    const main = video(mp4, { duration: 2700, videoWidth: 1920, videoHeight: 1080 });
    const listed = video('', { children: [{ localName: 'source', type: 'application/x-mpegurl', getAttribute: () => hls }] });
    const videos = [...ads, listed, main, video(protectedURL, { mediaKeys: {} }),
        video(media + 'stream.webm'), video('https://u:p@media.example/secret.mp4')];
    const frame = {
        getAttribute: key => key === 'src' ? '/frame.html' : null,
        contentDocument: doc('https://source.example/frame.html', { videos: [video(iframe)] }),
        contentWindow: { performance: { getEntriesByType: () => [] } }
    };
    // Exercise ranking independently of capacity, then exercise a long page.
    showDocument(doc(ready, {
        videos: videos.slice(22), frames: [frame],
        audio: [video(audioURL)], html: [{ tagName: 'SCRIPT', attributes: [],
            firstChild: { nodeType: 3, substringData: (start, length) =>
                JSON.stringify(fromHTML.replace('&', '&amp;')).slice(start, start + length) } }]
    }), [{ name: hiddenHLS }, { name: protectedURL }]);
    const shared = await run('links', 'links');
    const links = shared.urls;
    assert.equal(shared.kinds[0], 'MP4');
    assert.equal(shared.durations[0], 2700);
    assert.equal(links[0], mp4);
    for (const url of [mp4, hls, iframe, hiddenHLS, fromHTML, audioURL, protectedURL]) assert.ok(links.includes(url), url);
    const inspectHTML = document.createTreeWalker;
    document.createTreeWalker = () => { throw new Error('duplicate full scan'); };
    result = await run('capture', 'same');
    assert.equal((await run('capture', 'same-again')).rows[0].duration, 2700);
    const capturable = global.mediaDiscoveryJob.entries.map(entry => entry.url);
    assert.equal((await run('confirm', 'same-again', 0)).url, mp4);
    assert.equal(global.mediaDiscoveryJob, null);
    document.createTreeWalker = inspectHTML;
    assert.ok(!JSON.stringify(result).includes('media.example'));
    assert.equal(result.rows[0].evidence, 'currentSrc');
    assert.ok(capturable.every(url => links.includes(url)));
    for (const url of [audioURL, protectedURL, media + 'stream.webm']) assert.ok(!capturable.includes(url));
    for (const url of [hls, iframe, hiddenHLS, fromHTML]) {
        const job = await run('capture', 'source');
        const row = global.mediaDiscoveryJob.entries.findIndex(entry => entry.url === url);
        assert.ok(row >= 0 && row < job.rows.length, url);
        assert.equal((await run('confirm', 'source', row)).url, url);
    }

    showDocument(doc(ready, { frames: [frame] }));
    await run('capture', 'iframe-replaced');
    frame.contentDocument = doc('https://source.example/frame.html', { videos: [video(iframe)] });
    assert.equal(await run('confirm', 'iframe-replaced', 0), null);

    showDocument(doc(ready, { videos }));
    result = await run('capture', 'many');
    assert.ok(result.rows.length > 2 && result.rows.length <= 16);
    assert.equal((await run('confirm', 'many', 0)).url, mp4);
    assert.ok(!(await run('links', 'filter', -1, '', ['main.mp4'])).urls.includes(mp4));
    await run('capture', 'filter');
    assert.equal(await run('confirm', 'filter', 0, '', ['main.mp4']), null);
    showDocument(doc(ready, { videos: ads }), [{ name: hiddenHLS }]);
    result = await run('capture', 'ad-ranking');
    assert.equal(result.rows[0].evidence, 'timing');
    assert.equal((await run('confirm', 'ad-ranking', 0)).url, hiddenHLS);
    showDocument(doc(ready, { videos }));
    await run('capture', 'changed');
    history.length += 2;
    assert.equal(await run('confirm', 'changed', 0), null);
    await run('capture', 'navigation');
    window.navigation.currentEntry.key = 'other';
    assert.equal(await run('confirm', 'navigation', 0), null);
    await run('capture', 'replaced');
    videos[videos.indexOf(main)] = { ...main };
    assert.equal(await run('confirm', 'replaced', 0), null);
    await run('capture', 'location');
    location.href += '-changed';
    assert.equal(await run('confirm', 'location', 0), null);
    showDocument(doc(ready, { videos: [main] }));
    await run('capture', 'new-source');
    main.currentSrc = media + 'different.mp4';
    assert.equal(await run('confirm', 'new-source', 0), null);
    await run('capture', 'stale-token');
    await run('clear', 'other-job');
    assert.equal((await run('confirm', 'stale-token', 0)).url, main.currentSrc);
    await run('capture', 'scrub');
    await run('clear', 'scrub');
    assert.equal(global.mediaDiscoveryJob, null);
    assert.equal(await run('confirm', 'scrub', 0), null);

    const fresh = key => discovery('capture', '', key, -1, [], false, false, main.currentSrc, false);
    showDocument(doc(ready, { videos: [main] }));
    await run('links', 'shared');
    assert.equal((await run('capture', 'cached')).reused, true);
    const same = await fresh('fresh-same');
    assert.equal(same.reused, undefined);
    assert.equal(same.rows[0].previous, true);
    assert.equal(await run('confirm', 'cached', 0), null);
    assert.equal((await run('download', 'shared', 0)).url, main.currentSrc);
    global.mediaLinkJob.ready = new Promise(() => {});
    const stuck = run('capture', 'stuck');
    const next = fresh('replacement');
    assert.equal(await stuck, null);
    assert.equal((await next).rows[0].previous, true);
    showDocument(doc(ready, { videos: [main] }));
    assert.equal(await run('locator', 'replacement', 0), null);
    assert.equal((await run('capture', 'new-doc')).reused, undefined);
    assert.equal(await run('download', 'shared', 0), null);
    await run('clear', 'shared');
    showDocument(doc(ready));
    assert.equal(await discovery('compare', '', '', -1, [], false, false, main.currentSrc), 'empty');
    assert.equal((await fresh('fresh-empty')).status, 'unsupported');
    assert.equal(global.mediaDiscoveryJob, null);

    const late = [ads[0]];
    showDocument(doc(ready, { videos: late }));
    const waiting = run('capture', 'late');
    setTimeout(() => late.push(main), 80);
    const lateResult = await waiting;
    assert.equal(lateResult.rows[0].duration, 2700);
    assert.equal((await run('confirm', 'late', 0)).url, main.currentSrc);
    for (const mode of ['capture', 'links']) {
        showDocument(doc(ready, { readyState: 'loading' }));
        const cancelled = run(mode, 'cancelled');
        await run('clear', 'cancelled');
        assert.equal(await cancelled, null);
    }
    showDocument(doc(ready, { readyState: 'loading' }));
    assert.equal((await run('capture', 'pending')).status, 'pending');
    document.readyState = 'complete';
    assert.equal((await run('capture', 'unsupported')).status, 'unsupported');
    assert.equal(global.mediaDiscoveryJob, null);
    window.top = {};
    assert.equal(await run('capture', 'frame'), null);
}
async function fixture(options = {}) {
    const { kind = 'mp4', count = 12, picture = () => 'valid', deny = false, blockLoad = false,
        cancelOn, recoverAt, budget = 240_000, badJPEG = false, portrait = false,
        native = true, mediaError = 0, encrypted = false, seekableAfter = 0,
        metadataOnly = false, frameStalled = false, bundledOnly = false, mms = false, hls = false,
        origin = 'null', stallAttach = false } = options;
    const duration = 3600, messages = [], cancellations = [], canvasDraws = [];
    const frames = new Map(), timers = new Map(), late = [];
    let clock = 0, counter = 0, video, api, reloads = 0, resolved = false, injectedLate = false;
    const canvasList = [];
    function makeVideo() {
        let seek = 0, position = 0, nudges = 0;
        const player = {
            src: '', readyState: 0, duration, error: null, networkState: 2, seeking: false, playing: false,
            buffered: { length: 1, start: () => 0, end: () => duration },
            get seekable() { return { length: clock >= seekableAfter ? 1 : 0 }; },
            canPlayType(type) {
                if (kind === 'm3u8') assert.ok(['application/vnd.apple.mpegurl', 'application/x-mpegURL'].includes(type));
                else assert.equal(type, 'video/mp4');
                return native ? 'maybe' : '';
            },
            get videoWidth() { return portrait ? (seek > 1800 ? 540 : 360) : 640; },
            get videoHeight() { return portrait ? (seek > 1800 ? 960 : 640) : 360; },
            get index() { return Math.round((seek / duration * 100 - 5) / 93 * (count - 1)); },
            get currentTime() { return position; },
            set currentTime(value) {
                if (Math.abs(seek - value) > 0.5) nudges = 0;
                seek = value;
                position = value;
                this.seeking = picture(this.index) === 'missing' || (this.index === recoverAt && nudges++ === 0);
                this.readyState = this.seeking ? 1 : 2;
            },
            cloneNode() { return makeVideo(); },
            replaceWith(other) { video = other; reloads++; },
            removeAttribute(name) {
                if (name === 'src') this.src = '';
                else assert.equal(name, 'crossorigin');
            },
            addEventListener(name, callback) {
                if (name === 'encrypted') this.onEncrypted = callback;
            },
            load() {
                this.error = this.src && mediaError ? { code: mediaError } : null;
                this.readyState = this.src && !blockLoad && !this.error ? (metadataOnly ? 1 : 2) : 0;
                if (this.src && encrypted) this.onEncrypted?.();
            },
            play() { this.playing = true; return Promise.resolve(); },
            pause() { this.playing = false; },
            advance(ms) { if (this.playing && !this.seeking && !frameStalled) position += ms / 1000; },
            requestVideoFrameCallback(callback) {
                const id = ++counter;
                frames.set(id, { callback, player: this });
                return id;
            },
            cancelVideoFrameCallback(id) {
                if (frames.has(id)) late.push(frames.get(id).callback);
                frames.delete(id);
                cancellations.push(id);
            }
        };
        return player;
    }

    function makeCanvas() {
        const c = { width: 0, height: 0, tone: 0 };
        canvasList.push(c);
        const context = {
            drawImage(input, ...geom) {
                if (input === video) {
                    const classification = picture(video.index);
                    if (classification === 'throw') throw new Error('draw callback failed');
                    c.tone = classification === 'black' ? 0 : classification === 'duplicate' ? 35 : 35 + 12 * video.index;
                } else {
                    c.tone = input.tone;
                    if (geom.length === 8) canvasDraws.push(geom);
                }
            },
            getImageData(_, __, w, h) {
                if (deny) throw Object.assign(new Error('private.example/token'), { name: 'SecurityError' });
                return { data: new Uint8ClampedArray(w * h * 4).fill(c.tone) };
            },
            fillRect() {},
            fillText() {}
        };
        c.getContext = () => context;
        c.toDataURL = (type, quality) => {
            assert.equal(type, 'image/jpeg');
            assert.equal(quality, 0.6);
            return badJPEG ? 'data:,' : 'data:image/jpeg;base64,YWJjZA==';
        };
        return c;
    }

    video = makeVideo();
    const world = {
        window: { webkit: { messageHandlers: { ccclb: { postMessage(message) {
            messages.push(JSON.parse(JSON.stringify(message)));
            if (`${message.phase}:${message.completed ?? ''}` === cancelOn) api.cancel();
        } } } } },
        performance: { now: () => clock },
        document: { getElementById: () => video, createElement: makeCanvas },
        setTimeout(callback, ms) {
            const id = ++counter;
            timers.set(id, { at: clock + ms, callback });
            return id;
        },
        clearTimeout(id) { timers.delete(id); }
    };
    if (options.offline) {
        world.Image = class {
            naturalWidth = 640;
            naturalHeight = 360;
            async decode() { this.tone = Number(this.src); }
        };
    }
    world.window.origin = origin;
    if (mms) world.window.ManagedMediaSource = class {};
    if (hls) {
        world.window.Hls = class {
            static isSupported() { return true; }
            static Events = Object.fromEntries(
                ['MEDIA_ATTACHED', 'MANIFEST_LOADED', 'MANIFEST_PARSED', 'FRAG_LOADED', 'FRAG_BUFFERED', 'ERROR']
                    .map(name => [name, name]));
            handlers = {};
            on(event, callback) { this.handlers[event] = callback; }
            loadSource(url) {
                assert.equal(url, 'https://media.example/fixture.m3u8?token=short-lived#t=0');
                this.handlers.MANIFEST_LOADED();
                this.handlers.MANIFEST_PARSED();
            }
            attachMedia(player) {
                assert.equal(player.disableRemotePlayback, true);
                if (stallAttach) return;
                this.player = player;
                player.readyState = 2;
                this.handlers.MEDIA_ATTACHED();
                this.handlers.FRAG_LOADED();
                this.handlers.FRAG_BUFFERED();
            }
            destroy() { if (this.player) this.player.readyState = 0; }
        };
    }
    vm.runInNewContext(read('CCCLBCapture'), world);
    api = world.window.ccclbCapture;
    const run = api.start(`https://media.example/fixture.${kind}?token=short-lived#t=0`,
        kind === 'm3u8' ? 'HLS' : 'MP4', count, budget, bundledOnly, options.offline);
    const duplicate = api.start('https://media.example/other.mp4', 'MP4', count, budget);
    assert.equal(await duplicate, false);
    run.then(() => { resolved = true; });
    for (let step = 0; !resolved && step < 10_000; step++) {
        const [next] = [...timers].sort((a, b) => a[1].at - b[1].at);
        if (next) {
            const [id, task] = next;
            video.advance(task.at - clock);
            clock = task.at;
            for (const [handle, frame] of [...frames]) {
                if (frame.player.playing && !frameStalled && picture(video.index) !== 'unconfirmed') {
                    frames.delete(handle);
                    frame.callback(0, { mediaTime: frame.player.currentTime });
                }
            }
            timers.delete(id);
            task.callback();
        }
        await new Promise(resolve => setImmediate(resolve));
    }
    assert.ok(resolved, 'script finished within fixture bounds');
    for (const callback of late) {
        injectedLate = true;
        callback(0, { mediaTime: video.currentTime });
    }
    assert.equal(video.src, '');
    assert.equal(video.playing, false);
    assert.equal(timers.size, 0);
    assert.ok(canvasList.every(c => c.width === 0 && c.height === 0));
    return { messages, cancellations, injectedLate, canvasDraws, reloads };
}

(async () => {
    // NativeFrames hands compressed tiles to this exact offline entry point.
    const tiles = Array.from({length: 16}, (_, i) => ({
        status: 'valid', jpeg: String(35 + 12 * i), time: 180 + i * 223.2
    }));
    const seed = JSON.stringify({duration: 3600, box: [0, 0, 1, 1], tiles});
    const offline = {local: true, nativeTiles: true, seed, retain: true, strict: true};
    const composed = await fixture({count: 16, offline});
    const result = composed.messages.at(-1);
    assert.equal(result.phase, 'result');
    assert.equal(result.report.frames.filter(f => f.status === 'valid').length, 16);
    assert.equal(composed.messages.filter(m => m.phase === 'lab' && m.name === 'valid').length, 16);
    assert(!composed.messages.some(m => m.phase === 'engine'));
    const crop = await fixture({count: 16, offline: {...offline, seed: result.tiles, nativeTiles: false, inset: 0.06}});
    assert.deepEqual(crop.messages.at(-1).report.frames, result.report.frames);
    assert(!crop.messages.some(m => m.phase === 'engine'));
    tiles[14].jpeg = tiles[0].jpeg;
    tiles[15].status = 'missing';
    const partialSeed = JSON.stringify({duration: 3600, box: [0, 0, 1, 1], tiles});
    const partialGrid = await fixture({count: 16, offline: {...offline, seed: partialSeed}});
    assert.equal(partialGrid.messages.at(-1).report.frames.filter(f => f.status === 'valid').length, 14);
    const failedGrid = await fixture({count: 16, offline: {...offline, seed}, badJPEG: true});
    assert.equal(failedGrid.messages.at(-1).phase, 'failure');
    assert(!failedGrid.messages.some(m => m.phase === 'engine'));
    console.log('Offline MP4 16/16, crop, duplicate/missing, compose failure PASS');
    await discoveryFixtures();
    for (const [kind, count] of [['mp4', 12], ['m3u8', 16]]) {
        const { messages, canvasDraws } = await fixture({ kind, count, portrait: count === 16, seekableAfter: 350 });
        const { report } = messages.at(-1);
        assert.deepEqual(messages.slice(-3).map(message => message.phase), ['finalize', 'runtime', 'result']);
        assert.equal(report.frames.length, count);
        assert.ok(report.frames.every(frame => frame.status === 'valid'));
        assert.ok(Math.abs(report.frames[0].time - 180) < 1);
        assert.ok(Math.abs(report.frames.at(-1).time - 3528) < 1);
        assert.ok(canvasDraws.every(([, , w, h, , , dw, dh]) => Math.abs(w / h - dw / dh) < 0.001));
    }
    for (const options of [
        { kind: 'm3u8', native: false, mms: true, hls: true },
        { kind: 'm3u8', native: false, mms: true, hls: true, origin: 'https://media.example', stallAttach: true }
    ]) {
        const { messages } = await fixture(options);
        assert.equal(messages.filter(message => message.phase === 'hlsFallback').length, 1);
        assert.equal(messages.at(-1).phase, 'hlsNeedsDocument');
        assert.ok(!messages.some(message => message.phase === 'capture'));
    }
    const bundled = await fixture({
        kind: 'm3u8', mms: true, hls: true, origin: 'http://127.0.0.1:49152', bundledOnly: true, mediaError: 4
    });
    assert.equal(bundled.messages.at(-1).phase, 'result');
    assert.ok(bundled.messages.at(-1).report.frames.every(frame => frame.status === 'valid'));
    assert.ok(bundled.messages.some(message => message.point === 'segmentBuffered'));
    assert.ok(!bundled.messages.some(message => message.phase === 'hlsNeedsDocument'));
    const partial = await fixture({
        recoverAt: 5, picture: i => ['valid', 'black', 'duplicate', 'unconfirmed', 'missing', 'valid', 'throw'][i] || 'valid'
    });
    assert.deepEqual(partial.messages.at(-1).report.frames.slice(0, 7).map(frame => frame.status),
        ['valid', 'black', 'duplicate', 'unconfirmed', 'missing', 'valid', 'missing']);
    assert.ok(partial.messages.at(-1).report.recoveries > 0);
    assert.ok(partial.injectedLate);
    for (const [args, expected] of [
        [{ deny: true }, 'canvasAccess'],
        [{ kind: 'm3u8', native: false }, 'unsupportedMedia'],
        [{ mediaError: 4 }, 'mediaLoad'], // Includes CORS failure before metadata.
        [{ mediaError: 3 }, 'mediaDecode'],
        [{ encrypted: true }, 'protectedMedia'],
        [{ seekableAfter: Infinity }, 'notSeekable'],
        [{ blockLoad: true }, 'requestTimeout'],
        [{ metadataOnly: true }, 'metadataTimeout'],
        [{ picture: () => 'missing' }, 'seekFailed'],
        [{ frameStalled: true }, 'frameUnavailable'],
        [{ picture: () => 'black' }, 'noFrames'],
        [{ picture: () => 'unconfirmed' }, 'noFrames'],
        [{ badJPEG: true }, 'invalidResult']
    ]) {
        const result = await fixture(args);
        assert.deepEqual(result.messages.at(-1), { phase: 'failure', code: expected });
        const sample = result.messages.at(-2).sample;
        assert.equal(typeof sample.readyState, 'number');
        assert.equal(typeof sample.networkState, 'number');
        if (expected === 'metadataTimeout') assert.ok(sample.metadata && !sample.decoded);
        if (expected === 'frameUnavailable') assert.ok(sample.decoded && !sample.verifiedFrame);
        if (args.mediaError) assert.equal(sample.mediaError, args.mediaError);
        if (expected === 'canvasAccess') {
            assert.equal(sample.stage, 'canvas');
            assert(sample.decoded);
            assert(!result.messages.some(m => m.phase === 'result'));
        }
        assert.ok(!JSON.stringify(result.messages).includes('private.example'));
    }
    for (const cancelOn of ['capture:', 'progress:1', 'finalize:']) {
        const { messages } = await fixture({ cancelOn });
        assert.ok(!messages.some(message => message.phase === 'result' || message.phase === 'failure'));
    }
    console.log('CCCLB discovery, seek/frame quality, partial, deadline and cancellation fixtures PASS');
})().catch(error => { console.error(error); process.exit(1); });
