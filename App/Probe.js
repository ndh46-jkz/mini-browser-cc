(() => {
  const send = (event, value = 0, more = {}) =>
    webkit.messageHandlers.lab.postMessage({event, value, ...more});
  const token = crypto.getRandomValues(new Uint32Array(2)).join('-');
  let selected, candidates = [], previous = [], ticks = 0, entered = false;
  const active = () => navigator.userActivation ? +navigator.userActivation.isActive : -1;
  const fail = (step, e) => send(step + 'Error',
    ['NotAllowedError','NotSupportedError','InvalidStateError','AbortError','SecurityError'].indexOf(e?.name)+1);
  const source = v => v.currentSrc || v.src || v.querySelector('source[src]')?.src || '';
  function scan() {
    if (++ticks >= 55 || selected) clearInterval(timer);
    if (selected) return;
    candidates = Array.from(document.querySelectorAll('video')).slice(0,32);
    candidates.forEach((v,i) => {
      const r = v.getBoundingClientRect();
      const area = Math.round(Math.min(1000000, r.width*r.height));
      const url = source(v);
      const score = area + (v.readyState ? 200000 : 0) + (!v.paused ? 100000 : 0);
      const key = [i,url,score,!!v.mediaKeys].join('|');
      if (previous[i] === key) return;
      previous[i] = key;
      if (url || v.srcObject || v.readyState)
        send('candidate', score, {token,i,url:url.length <= 8192 ? url : '',protected:!!v.mediaKeys});
    });
    previous = Array.from(previous).slice(0,candidates.length);
  }
  const timer = setInterval(scan, 400);
  send('frame', +document.hidden);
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
    const v = selected || candidates[i];
    if (key !== token || !v?.isConnected || v.mediaKeys) return false;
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
