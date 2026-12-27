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
assert.doesNotMatch(workerSource, /BridgeManager|KeychainStore|WebViewPool|URLRequest|loadFileURL/);
assert.doesNotMatch(read('CCCLBDiscovery'), /\.play\(|\.pause\(|currentTime|fetch\(|XMLHttpRequest|document\.cookie/);
for (const name of ['CCCLBController', 'CCCLBSource', 'CCCLBWorkspaceView']) {
    assert.doesNotMatch(swift(name), /saveResource|saveEntry|openNewTab|objectWillChange/);
}
assert.match(swift('TabWebCoordinator'), /finishedPageEpoch == pageEpoch\.value/);
assert.match(swift('TabWebCoordinator'), /committedNavigation === navigation/);
assert.match(swift('CCCLBController'), /source\.releaseAuthority\(\)/);

const discovery = new Function('token', 'selection', read('CCCLBDiscovery'));
const href = 'https://source.example/Page?v=%2f&z=1#Exact';
const mp4 = { currentSrc: 'https://media.example/first.mp4', duration: 3600, videoWidth: 640, videoHeight: 360 };
const hls = { currentSrc: 'https://media.example/second.m3u8', duration: 180 };
const videos = [mp4, hls, { currentSrc: 'blob:https://source.example/1' },
    { currentSrc: 'https://media.example/private.mp4?signature=hidden' },
    { currentSrc: 'https://username:password@media.example/private.mp4' },
    { currentSrc: 'https://media.example/audio.mp3' }];
global.window = { navigation: { currentEntry: { key: 'main-entry' } } };
window.top = window;
global.location = { href };
global.history = { length: 1 };
global.document = {
    baseURI: href, readyState: 'complete',
    getElementsByTagName: tag => tag === 'video' ? videos : [{}]
};
const rows = discovery('a', -1);
assert.equal(rows.href, href);
assert.equal(rows.hasFrames, true);
assert.deepEqual(rows.rows.map(row => row.kind), ['MP4', 'HLS', '', '', '', '']);
assert.ok(!JSON.stringify(rows).includes('media.example'));
assert.equal(discovery('a', 1).url, hls.currentSrc);
assert.equal(discovery('a', 1), null);
discovery('b', -1);
history.length += 2;
assert.equal(discovery('b', 0), null); // URL A → B → A with new history.
discovery('c', -1);
location.href += 'new';
assert.equal(discovery('c', 0), null); // Completion from A while B is current.
location.href = href;
discovery('d', -1);
videos[0] = { ...mp4 };
assert.equal(discovery('d', 0), null); // Replaced video, even with identical locator.
discovery('e', -1);
videos[0].currentSrc = 'https://media.example/ad.mp4';
assert.equal(discovery('e', 0), null);
window.top = {};
assert.equal(discovery('f', -1), null);
window.top = window;
document.readyState = 'loading';
assert.equal(discovery('f', -1), null);
document.readyState = 'complete';
while (videos.length <= 16) videos.push(mp4);
assert.equal(discovery('f', -1).tooMany, true);

async function fixture(options = {}) {
    const { kind = 'mp4', count = 12, picture = () => 'valid', deny = false, blockLoad = false,
        cancelOn, recoverAt, budget = 240_000, badJPEG = false, portrait = false } = options;
    const duration = 3600, messages = [], cancellations = [], canvasDraws = [];
    const frames = new Map(), timers = new Map(), late = [];
    let clock = 0, counter = 0, video, api, reloads = 0, resolved = false, injectedLate = false;
    const canvasList = [];
    function makeVideo() {
        let seek = 0, position = 0, nudges = 0;
        const player = {
            src: '', readyState: 0, duration, error: null, seeking: false, playing: false,
            buffered: { length: 1, start: () => 0, end: () => duration },
            seekable: { length: 1 },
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
            removeAttribute(name) { assert.equal(name, 'src'); this.src = ''; },
            addEventListener() {},
            load() { this.readyState = this.src && !blockLoad ? 2 : 0; },
            play() { this.playing = true; return Promise.resolve(); },
            pause() { this.playing = false; },
            advance(ms) { if (this.playing && !this.seeking) position += ms / 1000; },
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
    vm.runInNewContext(read('CCCLBCapture'), world);
    api = world.window.ccclbCapture;
    const run = api.start(`https://media.example/fixture.${kind}`, count, budget);
    const duplicate = api.start('https://media.example/other.mp4', count, budget);
    assert.equal(await duplicate, false);
    run.then(() => { resolved = true; });
    for (let step = 0; !resolved && step < 10_000; step++) {
        const [next] = [...timers].sort((a, b) => a[1].at - b[1].at);
        if (next) {
            const [id, task] = next;
            video.advance(task.at - clock);
            clock = task.at;
            for (const [handle, frame] of [...frames]) {
                if (frame.player.playing && picture(video.index) !== 'unconfirmed') {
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
    for (const [kind, count] of [['mp4', 12], ['m3u8', 16]]) {
        const { messages, canvasDraws } = await fixture({ kind, count, portrait: count === 16 });
        const { report } = messages.at(-1);
        assert.deepEqual(messages.slice(-2).map(message => message.phase), ['finalize', 'result']);
        assert.equal(report.frames.length, count);
        assert.ok(report.frames.every(frame => frame.status === 'valid'));
        assert.ok(Math.abs(report.frames[0].time - 180) < 1);
        assert.ok(Math.abs(report.frames.at(-1).time - 3528) < 1);
        assert.ok(canvasDraws.every(([, , w, h, , , dw, dh]) => Math.abs(w / h - dw / dh) < 0.001));
    }
    const partial = await fixture({
        recoverAt: 5, picture: i => ['valid', 'black', 'duplicate', 'unconfirmed', 'missing', 'valid', 'throw'][i] || 'valid'
    });
    assert.deepEqual(partial.messages.at(-1).report.frames.slice(0, 7).map(frame => frame.status),
        ['valid', 'black', 'duplicate', 'unconfirmed', 'missing', 'valid', 'missing']);
    assert.ok(partial.messages.at(-1).report.recoveries > 0);
    assert.ok(partial.injectedLate);
    for (const [args, expected] of [
        [{ deny: true }, 'access'],
        [{ blockLoad: true }, 'loadTimeout'],
        [{ picture: () => 'black' }, 'noFrames'],
        [{ picture: () => 'unconfirmed' }, 'noFrames'],
        [{ badJPEG: true }, 'invalidResult']
    ]) {
        const result = await fixture(args);
        assert.deepEqual(result.messages.at(-1), { phase: 'failure', code: expected });
        assert.ok(!JSON.stringify(result.messages).includes('private.example'));
    }
    for (const cancelOn of ['capture:', 'progress:1', 'finalize:']) {
        const { messages } = await fixture({ cancelOn });
        assert.ok(!messages.some(message => message.phase === 'result' || message.phase === 'failure'));
    }
    console.log('CCCLB discovery, seek/frame quality, partial, deadline and cancellation fixtures PASS');
})().catch(error => { console.error(error); process.exitCode = 1; });
