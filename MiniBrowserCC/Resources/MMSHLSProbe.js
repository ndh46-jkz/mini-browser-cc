const events = [];
const record = event => { if (events.length < 40) events.push({event, ms: Math.round(performance.now() - started)}); };
const started = performance.now();
let hls, mediaRef;
const video = document.getElementById('v');
const result = {mms: typeof ManagedMediaSource === 'function', mse: typeof MediaSource === 'function', originMatches: location.origin === expectedOrigin, events, supported: !!window.Hls?.isSupported()};
try {
    if (!result.supported) return result;
    video.muted = true; video.playsInline = true; video.disableRemotePlayback = true;
    hls = new Hls({enableWorker:false, emeEnabled:false, maxBufferLength:1, maxMaxBufferLength:2,
        backBufferLength:0, progressive:true,
        fetchSetup:(context, init) => new Request(context.url, {...init, credentials:'omit'}),
        xhrSetup:xhr => { xhr.withCredentials = false; }});
    const create = URL.createObjectURL;
    URL.createObjectURL = function(object) {
        if (typeof ManagedMediaSource === 'function' && object instanceof ManagedMediaSource) {
            mediaRef = object;
            object.addEventListener('sourceopen', () => record('sourceopen'));
            object.addEventListener('sourceclose', () => record('sourceclose'));
        }
        return create.call(URL, object);
    };
    try {
        for (const [event, name] of [[Hls.Events.MEDIA_ATTACHED,'MEDIA_ATTACHED'],
            [Hls.Events.MANIFEST_PARSED,'manifestParsed'],[Hls.Events.FRAG_BUFFERED,'segmentBuffered']]) {
            hls.on(event, () => record(name));
        }
        hls.on(Hls.Events.ERROR, (_, data) => { result.fatal = !!data.fatal; record('hlsError'); });
        video.addEventListener('loadedmetadata', () => record('metadata'), {once:true});
        hls.on(Hls.Events.MEDIA_ATTACHED, () => video.play().catch(() => record('playRejected')));
        hls.loadSource(manifest); hls.attachMedia(video);
        video.play().catch(() => record('playRejected'));
        await new Promise(resolve => setTimeout(resolve, 10000));
        result.decoded = video.readyState >= 2 && video.videoWidth > 0;
        result.readyState = video.readyState; result.networkState = video.networkState;
        result.mediaError = video.error?.code ?? 0;
        if (result.decoded) {
            const canvas = document.createElement('canvas'); canvas.width = 16; canvas.height = 16;
            const ctx = canvas.getContext('2d'); ctx.drawImage(video, 0, 0, 16, 16);
            const bytes = ctx.getImageData(0, 0, 16, 16).data;
            result.canvas = bytes.some((value, index) => index % 4 !== 3 && value > 20);
            canvas.width = canvas.height = 0;
        }
    } finally { URL.createObjectURL = create; }
} catch (_) { result.exception = true; }
finally {
    hls?.destroy(); video.pause(); video.removeAttribute('src');
    video.querySelectorAll('source').forEach(source => source.remove()); video.load();
    await new Promise(resolve => setTimeout(resolve, 50));
    result.closedAfterDetach = mediaRef?.readyState === 'closed';
    record('cleaned');
}
return result;
