(() => {
  const send = (event, value = 0, more = {}) =>
    webkit.messageHandlers.lab.postMessage({event, value, ...more});
  const token = crypto.getRandomValues(new Uint32Array(2)).join('-');
  const ids = new WeakMap();
  let next = 0, selected, candidates = new Map(), previous = new Map(), ticks = 0, entered = false;
  const active = () => navigator.userActivation ? +navigator.userActivation.isActive : -1;
  const fail = (step, e) => send(step + 'Error',
    ['NotAllowedError','NotSupportedError','InvalidStateError','AbortError','SecurityError'].indexOf(e?.name)+1);
  const source = v => v.currentSrc || v.src || v.querySelector('source[src]')?.src || '';
  function scan() {
    if (++ticks >= 55 || selected) clearInterval(timer);
    if (selected) return;
    candidates.clear();
    Array.from(document.querySelectorAll('video')).slice(0,32).forEach(v => {
      const r = v.getBoundingClientRect();
      const area = Math.round(Math.min(1000000, r.width*r.height));
      const url = source(v);
      const score = area + (v.readyState ? 200000 : 0) + (!v.paused ? 100000 : 0);
      let id = ids.get(v);
      if (!id || id.url !== url || id.protected !== !!v.mediaKeys) {
        id = {i: ++next, url, protected:!!v.mediaKeys};
        ids.set(v,id);
      }
      const i = id.i;
      candidates.set(i,v);
      if (previous.get(i) === score) return;
      previous.set(i,score);
      if (url || v.srcObject || v.readyState)
        send('candidate', score, {token,i,url:url.length <= 8192 ? url : '',protected:!!v.mediaKeys});
    });
    for (const id of previous.keys()) if (!candidates.has(id)) previous.delete(id);
  }
  const timer = setInterval(scan, 400);
  send('frame', +document.hidden, {ua:navigator.userAgent || ''});
  document.addEventListener('visibilitychange', () => send('visibility', +document.hidden));
  document.addEventListener('playing', e => {
    if (e.target !== selected) send('sitePlaying', +!!e.target.muted);
  },true);
  function state() {
    const pip = selected.webkitPresentationMode === 'picture-in-picture' ||
      document.pictureInPictureElement === selected;
    if (entered !== pip) send((entered = pip) ? 'entered' : 'left');
  }
  function watch(v) {
    selected = v;
    clearInterval(timer);
    v.playsInline = true;
    send('ready',v.readyState);
    send('muted',+v.muted);
    for (const name of ['playing','pause','waiting','ended','error','encrypted'])
      v.addEventListener(name, () => send(name, name === 'error' ? v.error?.code || 0 : v.readyState));
    for (const name of ['webkitpresentationmodechanged','enterpictureinpicture','leavepictureinpicture'])
      v.addEventListener(name,state);
    let last = v.currentTime, moved = false;
    setInterval(() => {
      state();
      if (!moved && !v.paused && v.currentTime > last + .15) {
        moved = true;
        send('advanced',v.videoWidth);
      }
      if (!v.isConnected) send('removed');
    },300);
  }
  globalThis.lab = (key,i,step,delay) => {
    const v = selected || candidates.get(i);
    if (key !== token || !v?.isConnected || v.mediaKeys || (!selected && ids.get(v).url !== source(v))) return false;
    if (step === 'check') return true;
    if (!selected) watch(v);
    function perform() {
      send(step === 'play' ? 'playCall' : 'pipCall',active());
      try {
        if (step === 'play') {
          v.play().then(() => send('playResolved'), e => fail(step,e));
        } else if (v.webkitSupportsPresentationMode?.('picture-in-picture')) {
          v.webkitSetPresentationMode('picture-in-picture');
          send('webkitReturned');
        } else if (v.requestPictureInPicture) {
          v.requestPictureInPicture().then(() => send('standardResolved'), e => fail(step,e));
        } else send('unsupported');
      } catch(e) { fail(step,e); }
    }
    if (delay) setTimeout(perform,1100); else perform();
    return true;
  };
})();
