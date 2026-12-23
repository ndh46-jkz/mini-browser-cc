const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const { webcrypto } = require('node:crypto');
const swift = fs.readFileSync('MiniBrowserCC/WebViewScripts.swift', 'utf8');
const script = swift.match(/static let imgTrackerJS = """\n([\s\S]*?)\n    """/)[1];

function frame() {
    let now = 0;
    let hit = null;
    const messages = [];
    const events = {};
    const window = {
        addEventListener(type, callback) { events[type] = callback; },
        webkit: { messageHandlers: { miniccImageGesture: { postMessage: x => messages.push(x) } } },
    };
    const document = {
        addEventListener(type, callback) { events[type] = callback; },
        elementFromPoint() { return hit; },
    };
    vm.runInNewContext(script, { window, document, crypto: webcrypto, performance: { now: () => now } });
    return {
        touch(path) { events.touchstart({ composedPath: () => path, touches: [{ clientX: 1, clientY: 1 }] }); },
        context(path) { events.contextmenu({ composedPath: () => path, clientX: 1, clientY: 1 }); },
        read: window.__miniccImageAtGesture,
        token() { return messages.at(-1); },
        advance(ms) { now += ms; },
        hit(node) { hit = node; },
        unload: events.pagehide,
    };
}

const main = frame();
const iframe = frame();
const wrapper = { localName: 'div', closest: () => null };
const standalone = {
    localName: 'img', isConnected: true, currentSrc: 'https://example.org/responsive?size=2&v=3',
    src: 'https://example.org/fallback', closest: () => null,
};
const anchor = { href: 'https://example.org/article' };
const linked = { ...standalone, currentSrc: '', closest: () => anchor };
main.touch([wrapper, standalone]);
assert.equal(main.read().src, standalone.currentSrc);
assert.equal(main.read().link, '');
assert.equal(main.read().token, main.token());
iframe.context([linked]);
assert.equal(iframe.read().src, linked.src);
assert.equal(iframe.read().link, anchor.href);
assert.notEqual(main.token(), iframe.token());
const prior = main.token();
main.touch([wrapper]);
assert.notEqual(main.token(), prior);
assert.equal(main.read(), null);
main.hit({ closest: () => standalone });
main.touch([wrapper]);
assert.equal(main.read().src, standalone.currentSrc);
main.advance(3001);
assert.equal(main.read(), null);
iframe.unload();
assert.equal(iframe.read(), null);
linked.isConnected = false;
iframe.context([linked]);
assert.equal(iframe.read(), null);
console.log('Image gesture regression passed');
