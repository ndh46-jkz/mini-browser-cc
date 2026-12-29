
    const events = [];
    const started = performance.now();
    const record = (event) => {
        if (events.length < 40) events.push({event, ms: Math.round(performance.now() - started)});
    };
    let media, objectURL, video;
    const listeners = [];
    const on = (target, name) => {
        const callback = () => record(name);
        target.addEventListener(name, callback);
        listeners.push(() => target.removeEventListener(name, callback));
    };
    const result = {originMatches: typeof expectedOrigin === 'undefined' || location.origin === expectedOrigin, variant, mse: typeof MediaSource === 'function',
        mms: typeof ManagedMediaSource === 'function', events};
    try {
        if (!result.mms) { result.unsupported = true; return result; }
        const original = document.getElementById('v');
        video = variant === 'freshElement' ? document.createElement('video') : original.cloneNode(false);
        video.removeAttribute('src');
        original.pause(); original.removeAttribute('src'); original.load();
        original.replaceWith(video);
        video.muted = true;
        video.playsInline = true;
        video.disableRemotePlayback = variant !== 'remoteEnabled';
        video.removeAttribute('crossorigin');
        for (const name of ['loadstart', 'emptied', 'error', 'abort', 'loadedmetadata', 'canplay']) on(video, name);
        media = new ManagedMediaSource();
        record('constructed');
        for (const name of ['sourceopen', 'sourceclose', 'sourceended', 'startstreaming', 'endstreaming']) on(media, name);
        objectURL = URL.createObjectURL(media);
        record('objectURLCreated');
        if (variant === 'loadBeforeSource') { video.load(); record('loadBeforeSource'); }
        if (variant === 'srcProperty') video.src = objectURL;
        else {
            const source = document.createElement('source');
            source.src = objectURL;
            source.type = 'video/mp4';
            video.appendChild(source);
        }
        record('sourceAssigned');
        if (variant !== 'noLoad') { video.load(); record('loadCalled'); }
        if (variant !== 'noPlay') {
            video.play().then(() => record('playResolved'), error => {
                result.playError = error.name; record('playRejected');
            });
        }
        // Fixed observation window for attachment only. No metadata is expected without media bytes.
        await new Promise(resolve => setTimeout(resolve, 3000));
        Object.assign(result, {readyState: video.readyState, networkState: video.networkState,
            mediaError: video.error?.code ?? 0, mediaState: media.readyState,
            connected: video.isConnected, remoteDisabled: video.disableRemotePlayback,
            sourceChildren: video.querySelectorAll('source').length, hasCurrentSource: !!video.currentSrc,
            opened: events.some(e => e.event === 'sourceopen')});
    } catch (error) {
        result.exception = error.name;
    } finally {
        if (video) {
            video.pause(); video.removeAttribute('src');
            video.querySelectorAll('source').forEach(source => source.remove());
            video.load();
            await new Promise(resolve => setTimeout(resolve, 50));
            result.closedAfterDetach = media?.readyState === 'closed';
        }
        listeners.forEach(remove => remove());
        if (objectURL) URL.revokeObjectURL(objectURL);
        record('cleaned');
    }
    return result;
