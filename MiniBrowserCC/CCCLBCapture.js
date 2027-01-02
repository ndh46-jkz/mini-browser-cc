// Capture core adapted from CCCLB G.2.3D1.0 (see Phase 06 checkpoint).
(() => {
    'use strict';
    const state = { stop: false, shots: [], box: null };
    const now = () => performance.now();
    const emit = (phase, fields = {}) => {
        if (!state.stop) window.webkit.messageHandlers.ccclb.postMessage({ phase, ...fields });
    };
    let lab = {}, fatalReason;
    let lastProgress = -Infinity, segmentCount = 0, measuredBytes = 0, measuredResponses = 0;
    // Wake only on a relevant media event. The timer covers omitted WebKit events.
    let wake;
    function waitMedia(ms, events = []) {
        if (!lab.auto) return sleep(ms);
        const player = video;
        return new Promise((resolve, reject) => {
            const finish = () => {
                clearTimeout(sleepTimer);
                for (const event of events) player.removeEventListener?.(event, finish);
                wake = rejectSleep = null;
                state.stop ? reject(new Error('cancel')) : resolve();
            };
            wake = rejectSleep = finish;
            for (const event of events) player.addEventListener(event, finish, { once: true });
            sleepTimer = setTimeout(finish, ms);
        });
    }
    const mark = (name, a = 0, b = 0, c = 0) => {
        if (lab.trace) emit('lab', { name, a: Math.round(a) || 0, b: Math.round(b) || 0, c: Number.isFinite(c) ? Math.round(c) : 0 });
    };
    const fail = code => { throw new Error(code); };
    let video = document.getElementById('v');
    let sleepTimer, rejectSleep, cancelFrame, grid;
    let protectedMedia = false;
    let hls, hlsFailure, useHLS = false, metadataSeen = false;
    let hlsAttached = false, hlsManifestParsed = false;
    let stage = 'request', stageStart = now(), verifiedFrame = false;
    const elapsed = {};
    function addElapsed() {
        elapsed[stage] = Math.min(480_000, (elapsed[stage] ?? 0) + Math.round(now() - stageStart));
        stageStart = now();
    }
    function enter(next) {
        if (stage === next) return;
        addElapsed();
        stage = next;
    }
    function playerSample() {
        return {
            readyState: video.readyState, networkState: video.networkState, mediaError: video.error?.code ?? 0,
            metadata: metadataSeen || video.readyState >= 1, seekable: video.seekable.length > 0,
            decoded: video.readyState >= 2 && video.videoWidth > 0
        };
    }
    function runtime(player = playerSample()) {
        addElapsed();
        emit('runtime', { sample: { stage, elapsed, verifiedFrame, ...player } });
    }
    const sleep = ms => new Promise((resolve, reject) => {
        rejectSleep = reject;
        sleepTimer = setTimeout(() => {
            rejectSleep = null;
            resolve();
        }, ms);
    });
    const clearCanvas = canvas => { canvas.width = canvas.height = 0; };
    function releaseVideo() {
        const engine = hls;
        hls = null;
        engine?.destroy();
        hlsFailure = null;
        video.pause();
        video.removeAttribute('src');
        video.load();
    }
    function cancel() {
        if (state.stop) return true;
        state.stop = true;
        lab = {};
        clearTimeout(sleepTimer);
        rejectSleep?.(new Error('cancel'));
        rejectSleep = null;
        cancelFrame?.();
        releaseVideo();
        for (const shot of state.shots) if (shot?.canvas) clearCanvas(shot.canvas);
        state.shots = [];
        if (grid) clearCanvas(grid);
        grid = null;
        return true;
    }

    const playerFailures = new Set(['protectedMedia', 'unsupportedMedia', 'mediaLoad', 'mediaDecode', 'notSeekable']);

    function check(end) {
        if (state.stop) fail('cancel');
        if (protectedMedia || video.mediaKeys) fail('protectedMedia');
        if (hlsFailure) fail(hlsFailure);
        // MEDIA_ERR_SRC_NOT_SUPPORTED can also mean the request failed, e.g.
        // an expired URL or a CORS-blocked response. WebKit exposes no detail.
        if (video.error) fail(video.error.code === 3 ? 'mediaDecode' : 'mediaLoad');
        if (now() >= end) fail('deadline');
    }

    function attachHLS(url, player) {
        const Hls = window.Hls;
        const engine = new Hls({
            ...(lab.auto && lab.startAt > 0 ? { startPosition: lab.startAt } : {}),
            enableWorker: false, emeEnabled: false,
            maxBufferLength: 1, maxMaxBufferLength: 2, backBufferLength: 0,
            // Use an anonymous fetch where hls.js can use FetchLoader.
            // XHR runs in this worker's separate ephemeral WebKit store.
            ...(lab.progressive === false ? {} : {
                progressive: true,
                fetchSetup: (context, init) => new Request(context.url, { ...init, credentials: 'omit' }),
                xhrSetup: xhr => { xhr.withCredentials = false; }
            })
        });
        hls = engine;
        hlsAttached = hlsManifestParsed = false;
        let recoveries = 0;
        const reported = new Set();
        let fragmentSamples = 0;
        for (const [event, key] of [[Hls.Events.MANIFEST_LOADED, 'manifestTiming'],
            [Hls.Events.FRAG_LOADED, 'segmentTiming'], [Hls.Events.LEVEL_LOADED, 'levelTiming']]) {
            if (!event) continue;
            engine.on(event, (_, data) => {
                if (hls !== engine) return;
                lastProgress = now();
                if (key === 'segmentTiming') segmentCount++;
                const size = (data?.stats ?? data?.frag?.stats)?.loaded;
                if (Number.isSafeInteger(size) && size > 0) {
                    measuredResponses++;
                    measuredBytes += size;
                }
                if (!lab.trace) return;
                if (key === 'segmentTiming' && ++fragmentSamples > 32) {
                    if (fragmentSamples === 33) mark('segmentLimit', 32);
                    return;
                }
                const stats = data?.stats ?? data?.frag?.stats;
                const ms = stats?.loading?.end - stats?.loading?.start;
                mark(key, Number.isFinite(ms) && ms >= 0 ? ms : -1, stats?.retry ?? -1,
                    data?.networkDetails?.status || -1);
            });
        }
        const point = value => {
            if (!reported.has(value)) {
                reported.add(value);
                emit('hlsMilestone', { point: value });
            }
        };
        function transport(data) {
            if (!lab.trace || reported.has('transport')) return;
            const info = data?.networkDetails;
            if (!info) return;
            reported.add('transport');
            mark('transport', typeof XMLHttpRequest !== 'undefined' && info instanceof XMLHttpRequest ? 1 :
                typeof Response !== 'undefined' && info instanceof Response ? 2 : 0, info.status || 0);
        }
        engine.on(Hls.Events.MEDIA_ATTACHED, () => {
            if (hls !== engine || state.stop) return;
            hlsAttached = true;
            point('attached');
            // A play request made during attachment can reject before
            // WebKit has opened its MediaSource. Start the attached player.
            if (player.paused) player.play().catch(() => {
                if (hls === engine) point('playbackRejected');
            });
        });
        for (const [event, value] of [[Hls.Events.MANIFEST_LOADED, 'manifestLoaded'],
            [Hls.Events.MANIFEST_PARSED, 'manifestParsed'], [Hls.Events.FRAG_LOADED, 'segmentLoaded'],
            [Hls.Events.FRAG_BUFFERED, 'segmentBuffered']]) {
            engine.on(event, (_, data) => {
                if (hls !== engine) return;
                if (value === 'manifestLoaded') transport(data);
                if (value === 'manifestParsed') {
                    hlsManifestParsed = true;
                    // Only cap comparable video renditions. Do not force a low
                    // bitrate start or change audio/codec family to obtain a cap.
                    const levels = engine.levels || [];
                    if (lab.auto && levels.length > 1 && levels.every(l => l.width && l.height &&
                        l.videoCodec === levels[0].videoCodec && l.audioCodec === levels[0].audioCodec &&
                        l.width * levels[0].height === l.height * levels[0].width)) {
                        const cap = levels.findIndex(l => Math.max(l.width, l.height) >= 640);
                        if (cap >= 0) {
                            engine.autoLevelCapping = cap;
                            mark('renditionCap', cap, levels[cap].width, levels[cap].height);
                        }
                    }
                }
                point(value);
            });
        }
        for (const [event, key] of [[Hls.Events.LEVEL_LOADED, 'levelLoaded'], [Hls.Events.AUDIO_TRACK_LOADED, 'audioLoaded']]) {
            if (event) engine.on(event, () => { if (engine === hls && !reported.has(key)) {
                reported.add(key);
                mark(key);
            } });
        }
        engine.on(Hls.Events.ERROR, (_, data) => {
            if (hls !== engine || hlsFailure) return;
            transport(data);
            const detail = data.details || '';
            const codec = /incompatibleCodecs|addCodec/i.test(detail);
            const phase = codec ? 'codec' : /^(manifest|level|audioTrack)/.test(detail) ? 'playlist'
                : /^(frag|key)/.test(detail) ? 'segment' : 'media';
            const status = data.response?.code ?? data.networkDetails?.status ?? 0;
            if (lab.trace && !reported.has('detail:' + detail + !!data.fatal) && reported.size < 45) {
                reported.add('detail:' + detail + !!data.fatal);
                const parts = /^(manifest|level|audioTrack|frag|key|buffer)(LoadError|LoadTimeOut|ParsingError|IncompatibleCodecsError|AppendError|StalledError)?/.exec(detail);
                emit('lab', { name: parts?.[1] || 'other', detail: parts?.[2] || 'other',
                    a: Number.isInteger(status) ? status : 0, b: +!!data.fatal,
                    c: data.type === Hls.ErrorTypes.NETWORK_ERROR ? 1 : data.type === Hls.ErrorTypes.MEDIA_ERROR ? 2 : 0 });
            }
            // Report a failed request even when the library will retry it.
            // Each phase contributes at most one record per severity.
            const key = phase + (data.fatal ? ':fatal' : '');
            if ((phase !== 'media' || data.fatal) && !reported.has(key)) {
                reported.add(key);
                emit('hlsFailure', { stage: phase, status: Number.isInteger(status) ? status : 0, fatal: !!data.fatal });
            }
            if (!data.fatal) return;
            fatalReason = { code: phase, http: Number.isInteger(status) && status >= 100 && status <= 599 ? status : null };
            // Scriptable bounds recovery to non-manifest network or media failures.
            if (!codec && ![401,403,404,410].includes(status) && recoveries < 2) {
                if (data.type === Hls.ErrorTypes.NETWORK_ERROR && !/^manifest/i.test(detail)) {
                    mark("recovery", ++recoveries);
                    engine.startLoad();
                    return;
                }
                if (data.type === Hls.ErrorTypes.MEDIA_ERROR && hlsAttached) {
                    mark("recovery", ++recoveries);
                    engine.recoverMediaError();
                    return;
                }
            }
            wake?.();
            hlsFailure = codec ? 'unsupportedMedia' :
                data.type === Hls.ErrorTypes.MEDIA_ERROR ? 'mediaDecode' : 'mediaLoad';
        });
        mark("manifestRequest");
        engine.loadSource(url);
        mark("attach");
        engine.attachMedia(player);
    }

    async function openPlayer(url, kind, end) {
        enter('request');
        fatalReason = null;
        const next = video.cloneNode(false);
        next.removeAttribute('src');
        releaseVideo();
        video.replaceWith(next);
        video = next;
        const supported = kind === 'HLS'
            ? video.canPlayType('application/vnd.apple.mpegurl') || video.canPlayType('application/x-mpegURL')
            : video.canPlayType('video/mp4');
        if (!useHLS && !supported) fail('unsupportedMedia');
        // hls.js attaches a blob owned by this document. Its manifest and
        // segment requests still use WebKit CORS enforcement.
        const same = lab.strict && new URL(url).origin === window.origin;
        if ((!lab.strict && useHLS) || same) video.removeAttribute('crossorigin');
        else video.crossOrigin = 'anonymous';
        emit('engine', { hls: useHLS, anonymous: !!video.crossOrigin,
            version: useHLS ? window.Hls.version : '' });
        video.muted = true;
        video.disablePictureInPicture = true;
        video.disableRemotePlayback = true;
        video.addEventListener('loadedmetadata', () => {
            if (video === next) {
                metadataSeen = true;
                mark('metadata', video.videoWidth, video.videoHeight, video.duration * 1000);
            }
        }, { once: true });
        video.addEventListener('canplay', () => { if (video === next) mark('canPlay'); }, { once: true });
        video.addEventListener('encrypted', () => {
            if (video !== next) return;
            protectedMedia = true;
            releaseVideo();
        }, { once: true });
        if (useHLS) attachHLS(url, video);
        else {
            video.src = url;
            video.load();
        }
        video.play().catch(() => {});
        try {
            const loadStart = now();
            while (true) {
                if (lab.auto && lastProgress >= loadStart)
                    end = Math.min(state.deadline, Math.max(end, lastProgress + (lab.loadMs || 10000)));
                if (video.readyState >= 1) {
                    metadataSeen = true;
                    enter('metadata');
                }
                const hasVideo = video.readyState >= 2 && video.videoWidth > 0;
                const seekable = Number.isFinite(video.duration) && video.duration > 0 && video.seekable.length > 0;
                if (now() >= end && hasVideo && !seekable && !video.error && !protectedMedia && !state.stop)
                    fail('notSeekable');
                check(end);
                if (hasVideo && (seekable || (lab.relaxed && Number.isFinite(video.duration) && video.duration > 0))) { mark('seekable', video.readyState, video.networkState, +seekable); break; }
                await waitMedia(100, ['loadeddata', 'canplay', 'error']);
            }
        } finally {
            video.pause();
        }
    }

    function signature(canvas) {
        const small = document.createElement('canvas');
        small.width = 32;
        small.height = 18;
        try {
            const ctx = small.getContext('2d', { willReadFrequently: true });
            ctx.drawImage(canvas, 0, 0, 32, 18);
            return ctx.getImageData(0, 0, 32, 18).data;
        } finally {
            clearCanvas(small);
        }
    }

    function same(a, b, threshold = 0.45) {
        if (!a || !b || a.length !== b.length) return false;
        let sum = 0;
        for (let i = 0; i < a.length; i += 4)
            sum += Math.abs(a[i] - b[i]) + Math.abs(a[i + 1] - b[i + 1]) + Math.abs(a[i + 2] - b[i + 2]);
        return sum / (a.length * 0.75) < threshold;
    }

    async function drawFresh(ctx, canvas, target, end, prior) {
        enter('decode');
        const player = video;
        let rendered = null, frameID, active = true, error;
        const draw = () => ctx.drawImage(player, 0, 0, canvas.width, canvas.height);
        const begin = now(), start = player.currentTime;
        const first = !state.shots.length && !lab.seed;
        let retried = false;
        const drawFrame = (_, meta) => {
            if (!active || state.stop || player !== video || now() >= end) return;
            try {
                if (first ? Math.abs(meta.mediaTime - target) <= 0.25 :
                    meta.mediaTime >= target - 0.5 && meta.mediaTime <= target + 2.5) {
                    if (first) player.pause();
                    draw();
                    rendered = meta.mediaTime;
                    wake?.();
                    verifiedFrame = true;
                } else {
                    if (first && meta.mediaTime > target + 0.25) {
                        player.pause();
                        if (retried) { error = new Error('frameUnavailable'); return; }
                        retried = true;
                        player.currentTime = target;
                        player.play().catch(() => {});
                    }
                    frameID = player.requestVideoFrameCallback(drawFrame);
                }
            } catch (exception) {
                error = exception;
            }
        };
        cancelFrame = () => {
            active = false;
            if (frameID !== undefined) player.cancelVideoFrameCallback?.(frameID);
        };
        try {
            if (player.requestVideoFrameCallback) frameID = player.requestVideoFrameCallback(drawFrame);
            if (first && player.requestVideoFrameCallback) {
                // Arm the callback before the seek, so the first presented
                // frame can be sampled while paused. Resume only on a stall.
                player.pause();
                player.currentTime = target;
            } else player.play().catch(() => {});
            let resumed = false;
            let sig;
            let flushEnd, lastConfirmed;
            while (true) {
                if (error) throw error;
                check(end);
                if (first && rendered === null && !resumed && !player.seeking && now() - begin > 240) {
                    resumed = true;
                    player.play().catch(() => {});
                }
                if (rendered !== null) {
                    lastConfirmed = rendered;
                    sig = signature(canvas);
                    if (!same(prior, sig)) break;
                    flushEnd ??= Math.min(end, now() + 1200);
                    if (now() + 100 >= flushEnd) break;
                    frameID = player.requestVideoFrameCallback(drawFrame);
                    rendered = null;
                } else if (flushEnd && now() >= flushEnd) {
                    return { time: lastConfirmed, sure: true, sig };
                } else if (!flushEnd && now() - begin > 2000 && player.currentTime > start + 0.4) {
                    draw();
                    return { time: target, sure: false, sig: signature(canvas) };
                }
                await waitMedia(80);
            }
            return { time: rendered, sure: true, sig };
        } finally {
            cancelFrame();
            cancelFrame = null;
            player.pause();
        }
    }

    function bufJumpTarget(target) {
        for (let i = 0; i < video.buffered.length; i++) {
            const start = video.buffered.start(i), end = video.buffered.end(i);
            if (start - 0.5 <= target && target <= end + 0.5)
                return start > target ? Math.min(end, start + 0.05) : target;
        }
        return -1;
    }

    function bounds(ctx, width, height) {
        const pixels = ctx.getImageData(0, 0, width, height).data;
        const cols = new Uint16Array(width), rows = new Uint16Array(height);
        for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
            const i = (y * width + x) * 4;
            if (Math.max(pixels[i], pixels[i + 1], pixels[i + 2]) > 24) {
                cols[x]++;
                rows[y]++;
            }
        }
        const first = (line, n) => line.findIndex(value => value > n * 0.005);
        const last = (line, n) => line.length - 1 - first(line.slice().reverse(), n);
        const left = first(cols, height), top = first(rows, width);
        if (left === -1 || top === -1) return null;
        // Union normalized bounds, so ABR resolution changes do not move the crop.
        return [left / width, top / height, (last(cols, height) + 1) / width, (last(rows, width) + 1) / height];
    }

    async function capture(target, end, duration, recovered) {
        enter('seek');
        video.pause();
        let seek = target, nudged = false, jumps = 0;
        if (Math.abs(video.currentTime - seek) > 0.01) video.currentTime = seek;
        if (!lab.auto) await sleep(100);
        const started = now();
        const seekLimit = end;
        while (video.seeking || video.readyState < 2 || Math.abs(video.currentTime - seek) > 1.5) {
            if (lab.auto && lastProgress >= started)
                end = Math.min(state.deadline, Math.max(seekLimit, lastProgress + 9000));
            check(end);
            const elapsed = now() - Math.max(started, lab.auto ? lastProgress : started);
            if (!nudged && ((elapsed >= 2500 && !video.seeking) || (elapsed >= 4000 && video.readyState < 2))) {
                nudged = true;
                recovered('seekNudge');
                video.currentTime = seek;
            }
            if (jumps === 0 && elapsed >= 6000) {
                const jump = bufJumpTarget(seek);
                if (jump >= 0) {
                    jumps++;
                    recovered('bufferJump');
                    seek = Math.min(Math.max(target, duration - 0.2), Math.max(jump, seek + 0.15));
                    video.currentTime = seek;
                    video.play().catch(() => {});
                    await sleep(150);
                    video.pause();
                }
            }
            await waitMedia(100, ['seeked', 'loadeddata', 'canplay', 'error']);
        }
        check(end);
        const scale = Math.min(1, 640 / Math.max(video.videoWidth, video.videoHeight));
        const canvas = document.createElement('canvas');
        canvas.width = Math.max(1, Math.round(video.videoWidth * scale));
        canvas.height = Math.max(1, Math.round(video.videoHeight * scale));
        let keep = false;
        try {
            const ctx = canvas.getContext('2d', { willReadFrequently: true });
            const previous = state.shots.slice().reverse().find(shot => shot?.sig);
            const shown = await drawFresh(ctx, canvas, seek, end, previous?.sig);
            enter('canvas');
            const box = bounds(ctx, canvas.width, canvas.height);
            mark(shown.sure ? 'videoCallback' : 'clockOnly', shown.sure ? shown.time * 1000 : -1, canvas.width, canvas.height);
            if (box) {
                mark('boundsStart', box[0] * 10000, box[1] * 10000);
                mark('boundsEnd', box[2] * 10000, box[3] * 10000);
            }
            const time = Math.min(duration, Math.max(0, shown.time));
            if (!box) return { time, status: 'black' };
            if (!shown.sure) return { time, status: 'unconfirmed' };
            if (state.shots.some(shot => shot?.sig && same(shot.sig, shown.sig)))
                return { time, status: 'duplicate' };
            const old = state.box;
            if (!lab.seed) state.box = old ? box.map((value, i) => i < 2 ? Math.min(value, old[i]) : Math.max(value, old[i])) : box;
            keep = true;
            return { time, status: 'valid', sig: shown.sig, canvas };
        } finally {
            if (!keep) clearCanvas(canvas);
        }
    }

    function crop(canvas) {
        const [x0, y0, x1, y1] = state.box;
        if (lab.layout === 'embedded' || lab.inset >= 0) {
            const w = lab.layout === 'embedded' ? Math.min(canvas.width, canvas.height * 9 / 16) : canvas.width;
            const ratio = lab.layout === 'embedded' && lab.inset === 0.15 ? 0.7 : 1;
            const width = w * ratio, height = canvas.height * ratio;
            return [(canvas.width - width) / 2, (canvas.height - height) / 2, width, height];
        }
        const left = Math.max(0, Math.floor(x0 * canvas.width) - 2);
        const top = Math.max(0, Math.floor(y0 * canvas.height) - 2);
        const width = Math.min(canvas.width, Math.ceil(x1 * canvas.width) + 2) - left;
        const height = Math.min(canvas.height, Math.ceil(y1 * canvas.height) + 2) - top;
        if (width < canvas.width * 0.25 || height < canvas.height * 0.25)
            return [0, 0, canvas.width, canvas.height];
        return [left, top, width, height];
    }

    function compose(frames) {
        const first = state.shots.find(shot => shot.canvas);
        const [, , w, h] = crop(state.base || first.canvas);
        const count = frames.length;
        const cols = lab.layout === 'embedded' ? 6 : (lab.layout === 'portrait' || (lab.layout === 'auto' && h > w)) ? count / 2 : 4;
        const rows = Math.ceil(count / cols);
        const gap = 6, label = 18;
        const scale = Math.min(1, 320 / w, 470 / h, Math.sqrt(2_850_000 / (cols * rows * w * h)));
        const width = Math.max(1, Math.round(w * scale)), height = Math.max(1, Math.round(h * scale));
        const layout = { cols, gw: cols * (width + gap) + gap, gh: rows * (height + label + gap) + gap };
        grid = document.createElement('canvas');
        grid.width = layout.gw;
        grid.height = layout.gh;
        const ctx = grid.getContext('2d');
        ctx.fillStyle = '#000';
        ctx.fillRect(0, 0, grid.width, grid.height);
        ctx.font = w > h ? '10px sans-serif' : '12px sans-serif';
        frames.forEach(({ time, status }, i) => {
            const x = gap + i % layout.cols * (width + gap);
            const y = gap + Math.floor(i / layout.cols) * (height + label + gap);
            ctx.fillStyle = '#fff';
            const stamp = `${Math.floor(time / 60)}:${String(Math.floor(time % 60)).padStart(2, '0')}`;
            ctx.fillText(`${i + 1} | ${stamp}`, x + 2, y + label - 4 - (w > h ? 0 : 1), width - 4);
            const canvas = state.shots[i].canvas;
            if (canvas) {
                const [sx, sy, sw, sh] = crop(canvas);
                mark('crop', i + 1, sw, sh);
                mark('cropOffset', i + 1, sx, sy);
                const fit = Math.min(width / sw, height / sh);
                const dw = sw * fit, dh = sh * fit;
                ctx.drawImage(canvas, sx, sy, sw, sh, x + (width - dw) / 2, y + label + (height - dh) / 2, dw, dh);
                clearCanvas(canvas);
            } else {
                ctx.fillStyle = '#000';
                ctx.fillRect(x, y + label, width, height);
                ctx.fillStyle = '#fff';
                const previousFont = ctx.font;
                ctx.font = 'bold ' + Math.max(16, Math.floor(Math.min(width / 4, height / 3))) + 'px sans-serif';
                ctx.fillText('THIẾU', x + width * 0.1, y + label + height * 0.6, width * 0.8);
                ctx.font = previousFont;
            }
        });
        for (const quality of [0.6, 0.5, 0.4]) {
            const encoded = grid.toDataURL('image/jpeg', quality);
            if (encoded.startsWith('data:image/jpeg;base64,') && encoded.length <= 2_000_023)
                return encoded.slice(23);
        }
        fail('invalidResult');
    }

    // Session-only compressed originals. Never include these pixels in report/TRACE.
    function pack(duration) {
        if (!lab.retain) return '';
        const tiles = [];
        // Keep the full payload bounded. Credit unused space from small tiles
        // to later slots, reserving room for every missing or unvisited slot.
        const share = Math.floor(3800000 / state.shots.length);
        let spare = 0;
        try {
            // Reserve immutable tiles first, including ones after a repair hole.
            for (const shot of state.shots) if (shot.jpeg) spare += share - shot.jpeg.length;
            if (spare < 0) return '';
            for (const [i, shot] of state.shots.entries()) {
                const { time, status } = shot;
                if (!shot.canvas) { tiles.push({ time, status }); continue; }
                let jpeg = shot.jpeg;
                if (!jpeg) {
                    const limit = share + spare;
                    for (const quality of [0.88, 0.76, 0.6, 0.45, 0.32, 0.2]) {
                        jpeg = shot.canvas.toDataURL('image/jpeg', quality);
                        if (jpeg.startsWith('data:image/jpeg;base64,') && jpeg.length <= limit) break;
                        jpeg = null;
                    }
                    if (!jpeg) {
                        clearCanvas(shot.canvas);
                        state.shots[i] = { time, status: 'missing' };
                        tiles.push(state.shots[i]);
                        continue;
                    }
                    spare += share - jpeg.length;
                }
                tiles.push({ time, status, jpeg, sig: Array.from(shot.sig) });
            }
            const first = state.shots.find(shot => shot.canvas)?.canvas;
            if (!first) return '';
            state.base ??= {width:first.width, height:first.height};
            const payload = JSON.stringify({ duration, box: state.box, base:state.base, tiles });
            return payload.length <= 4000000 ? payload : '';
        } catch { return ''; }
    }

    async function restore(seed, times, end) {
        if (seed.tiles.length !== times.length || !seed.box) fail('sourceChanged');
        const anchor = seed.tiles.findIndex(t => t.status === 'valid');
        if (anchor < 0) fail('sourceChanged');
        if (!lab.local) {
            // Check one old timestamp as well as locator, document, kind and duration.
            // Never insert this probe into the output grid.
            mark('verifyAnchor', anchor + 1);
            const original = seed.tiles[anchor];
            const cutoff = Math.min(end, now() + 12000);
            let verified = false;
            for (const target of [times[anchor], original.time]) {
                const probe = await capture(target, cutoff, seed.duration, () => {});
                if (probe.canvas) clearCanvas(probe.canvas);
                const close = probe.sig && same(probe.sig, original.sig, 8);
                mark('anchorCheck', probe.time * 1000, original.time * 1000, probe.sig ? +close : -1);
                if (close && Math.abs(probe.time - original.time) <= 0.25) { verified = true; break; }
                if (now() >= cutoff) break;
            }
            if (!verified) fail('sourceChanged');
        }
        if (lab.nativeTiles) {
            const prior = lab.prior && JSON.parse(lab.prior);
            if (prior) {
                const index = prior.tiles.findIndex(t => t.status === 'valid');
                const old = prior.tiles[index], fresh = seed.tiles[index];
                if (!old || prior.duration !== seed.duration || !fresh?.jpeg || Math.abs(old.time - fresh.time) > .25)
                    fail('sourceChanged');
                const probe = await decodeTile(fresh);
                const verified = same(signature(probe), old.sig, 8);
                clearCanvas(probe);
                if (!verified) fail('sourceChanged');
                seed.box = prior.box;
                seed.base = prior.base;
                prior.tiles.forEach((tile, i) => { if (tile.status === 'valid') seed.tiles[i] = tile; });
            }
        }
        state.box = seed.box;
        state.base = seed.base;
        for (const [i, tile] of seed.tiles.entries()) {
            if (state.stop) fail('cancel');
            if (tile.status !== 'valid') {
                if (lab.local) state.shots[i] = tile;
                continue;
            }
            const canvas = await decodeTile(tile);
            if (lab.nativeTiles && !tile.sig) {
                const sig = signature(canvas);
                const box = bounds(canvas.getContext('2d'), canvas.width, canvas.height);
                if (!box || state.shots.some(shot => shot?.sig && same(shot.sig, sig))) {
                    clearCanvas(canvas);
                    state.shots[i] = seed.tiles[i] = {time:tile.time, status:box ? 'duplicate' : 'black'};
                    continue;
                }
                tile.sig = Array.from(sig);
                seed.base ??= {width:canvas.width, height:canvas.height};
            }
            state.shots[i] = { ...tile, canvas };
            if (lab.nativeTiles) emit('lab', { name:'valid', a:i + 1, b:Math.round(tile.time * 1000) });
        }
        if (lab.nativeTiles) lab.seed = JSON.stringify(seed);
    }

    async function decodeTile(tile) {
        const image = new Image();
        image.src = tile.jpeg;
        await image.decode();
        if (state.stop) fail('cancel');
        if (image.naturalWidth > 640 || image.naturalHeight > 640) fail('invalidResult');
        const canvas = document.createElement('canvas');
        canvas.width = image.naturalWidth;
        canvas.height = image.naturalHeight;
        canvas.getContext('2d').drawImage(image, 0, 0);
        return canvas;
    }

    let started = false;
    async function start(url, kind, count, budgetMs, bundledOnly = false, options = {}) {
        if (!started) lab = options;
        if (started || state.stop) return false;
        started = true;
        const began = now();
        // Leave time for JPEG encoding, tile transfer and native validation.
        const reserve = lab.retain && budgetMs > 20000 ? 5000 : 2000;
        const deadline = began + Math.min(lab.strict ? 480_000 : 240_000, budgetMs) - reserve;
        state.deadline = deadline;
        let loading = true;
        const Hls = window.Hls;
        const supportedHLS = kind === 'HLS' && Hls?.isSupported?.() === true;
        const mms = typeof window.ManagedMediaSource === 'function';
        if (kind === 'HLS' && !lab.local) emit('hlsCapability', { bundled: !!Hls, supported: supportedHLS,
            mse: typeof window.MediaSource === 'function', mms });
        try {
            const loadEnd = () => Math.min(deadline, now() + (lab.loadMs || 10_000));
            const seed = lab.seed ? JSON.parse(lab.seed) : null;
            if (lab.local) {
                if (!seed) fail('invalidResult');
                mark('recompose');
            } else if (lab.strict && !bundledOnly) {
                await openPlayer(url, kind, loadEnd());
            } else if (bundledOnly) {
                if (!supportedHLS) fail('unsupportedMedia');
                useHLS = true;
                await openPlayer(url, kind, loadEnd());
            } else {
                try {
                    await openPlayer(url, kind, loadEnd());
                } catch (exception) {
                    if (state.stop || protectedMedia || video.mediaKeys || metadataSeen || now() >= deadline ||
                        !['mediaLoad', 'unsupportedMedia', 'deadline'].includes(exception.message) ||
                        !supportedHLS) throw exception;
                    runtime();
                    emit('hlsFallback');
                    if (mms && window.origin === 'null') {
                        emit('hlsNeedsDocument');
                        return false;
                    }
                    useHLS = true;
                    try {
                        await openPlayer(url, kind, loadEnd());
                    } catch (fallbackError) {
                        // Keep the verified site context when it works. Try an
                        // actual HTTP document only if MMS stalled on attachment.
                        if (state.stop || protectedMedia || video.mediaKeys || metadataSeen ||
                            !mms || hlsAttached || !hlsManifestParsed ||
                            fallbackError.message !== 'deadline' || now() >= deadline - 2_000)
                            throw fallbackError;
                        runtime();
                        emit('hlsNeedsDocument');
                        return false;
                    }
                }
            }
            const duration = lab.local ? seed.duration : video.duration;
            if (seed && seed.duration !== duration) fail('sourceChanged');
            const loaded = now();
            let recoveries = 0, failures = 0, playerReloaded = false;
            let lastFrameFailure;
            let interruption;
            const recovered = action => { mark(action, ++recoveries); };
            loading = false;
            if (useHLS) runtime();
            emit('capture');
            const times = Array.from({ length: count }, (_, i) => (lab.fractions?.[i] ?? ((5 + 93 * i / (count - 1)) / 100)) * duration);
            if (seed) await restore(seed, times, deadline);
            for (const [i, target] of times.entries()) {
                if (state.shots[i]) {
                    mark('retained', i + 1);
                    emit('progress', { completed: i + 1 });
                    continue;
                }
                if (state.stop) return false;
                if (now() >= deadline) { interruption = { code: 'timeout' }; break; }
                if (failures >= 2 && !playerReloaded) {
                    if (lab.auto && i === count - 1 && state.shots.some(s => s?.canvas)) {
                        interruption = { code: lastFrameFailure || 'seekFailed' };
                        break;
                    }
                    playerReloaded = true;
                    recovered("reload");
                    try {
                        await openPlayer(url, kind, Math.min(deadline, now() + 10_000));
                    } catch (exception) {
                        if (state.stop || protectedMedia || video.mediaKeys || exception.name === 'SecurityError' ||
                            exception.message === 'protectedMedia' || !state.shots.some(s => s?.canvas)) throw exception;
                        interruption = fatalReason || { code: exception.message === 'deadline' ? 'timeout' : 'mediaLoad' };
                        break;
                    }
                    if (video.duration !== duration) fail('sourceChanged');
                    failures = 0;
                }
                try {
                    mark('seek', i + 1, target * 1000);
                    state.shots[i] = await capture(target, Math.min(deadline, now() + 9_000), duration, recovered);
                    failures = 0;
                } catch (exception) {
                    if (state.stop || protectedMedia || video.mediaKeys || exception.name === 'SecurityError' ||
                        exception.message === 'protectedMedia') throw exception;
                    if (playerFailures.has(exception.message)) {
                        if (!state.shots.some(s => s?.canvas)) throw exception;
                        interruption = hlsFailure && fatalReason ? fatalReason : { code: exception.message };
                        break;
                    }
                    if (exception.message === 'deadline') {
                        lastFrameFailure = stage === 'seek' ? 'seekFailed' :
                            stage === 'decode' ? 'frameUnavailable' : undefined;
                    }
                    mark('frameFailure', i + 1, stage === 'seek' ? 1 : stage === 'decode' ? 2 : 0);
                    state.shots[i] = { time: target, status: 'missing' };
                    failures++;
                }
                mark(state.shots[i]?.status || 'missing', i + 1, state.shots[i]?.time * 1000, video.readyState);
                emit('progress', { completed: i + 1 });
            }
            if (state.stop) return false;
            const captured = now();
            if (useHLS) emit('network', { segmentCount, measuredResponses, measuredBytes });
            if (state.stop || protectedMedia || video.mediaKeys) fail('protectedMedia');
            const frames = times.map((time, i) => {
                const shot = state.shots[i] ??= { time, status: 'missing' };
                return { time: shot.time, status: shot.status };
            });
            if (!frames.some(frame => frame.status === 'valid')) {
                const reason = frames.every(frame => frame.status === 'missing') ? lastFrameFailure : undefined;
                fail(now() >= deadline ? 'deadline' : reason ?? 'noFrames');
            }
            enter('compose');
            emit('finalize');
            if (state.stop) return false;
            const sample = lab.local ? null : playerSample();
            if (!lab.local) releaseVideo();
            const tiles = lab.local ? lab.seed : pack(duration);
            if (lab.retain && !tiles) fail('invalidResult');
            // Compose even the first preview from the canonical JPEG tiles.
            // Repaired previews thus decode identical bytes at retained slots.
            if (lab.retain && !lab.local) {
                const canonical = JSON.parse(tiles);
                for (const [i, tile] of canonical.tiles.entries()) {
                    const shot = state.shots[i];
                    if (!tile.jpeg) {
                        frames[i].status = tile.status;
                        continue;
                    }
                    if (shot.jpeg) continue;
                    const image = new Image();
                    image.src = tile.jpeg;
                    await image.decode();
                    if (state.stop) return false;
                    shot.canvas.getContext('2d').drawImage(image, 0, 0);
                }
            }
            mark('tileBytes', tiles.length);
            const jpeg = compose(frames);
            clearCanvas(grid);
            grid = null;
            state.shots = [];
            if (!lab.local) runtime(sample);
            emit('result', { jpeg, tiles, report: { duration, frames,
                interruption: interruption?.code || (frames.some(f => f.status === 'missing') ? lastFrameFailure : undefined) || null,
                http: interruption?.http ?? null, loadMs: Math.round(loaded - began),
                captureMs: Math.round(captured - loaded), composeMs: Math.round(now() - captured), recoveries } });
        } catch (exception) {
            if (exception.name === 'SecurityError') enter('canvas');
            const code = exception.name === 'SecurityError' ? 'canvasAccess' :
                playerFailures.has(exception.message) ? exception.message :
                exception.message === 'deadline' ? (loading ? (stage === 'request' ? 'requestTimeout' : 'metadataTimeout') : 'timeout') :
                ['noFrames', 'seekFailed', 'frameUnavailable', 'sourceChanged'].includes(exception.message) ? exception.message :
                stage === 'compose' ? 'invalidResult' : 'worker';
            if (!state.stop && useHLS) emit('network', { segmentCount, measuredResponses, measuredBytes });
            if (!state.stop) runtime();
            emit('failure', { code });
        } finally {
            cancel();
        }
        return true;
    }

    window.ccclbCapture = { start, cancel };
})();
