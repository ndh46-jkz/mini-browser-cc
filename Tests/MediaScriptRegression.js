// Run with: node Tests/MediaScriptRegression.js
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const { randomUUID } = require('node:crypto');
const source = fs.readFileSync('MiniBrowserCC/WebViewScripts.swift', 'utf8');
const script = source.match(/static let autoPiPJS = """\n([\s\S]*?)\n    """/)[1];

function runFrame() {
    let documentsScanned = 0;
    let observe;
    const messages = [];
    const viewEvents = {};
    const window = {
        addEventListener(type, callback) { viewEvents[type] = callback; },
        webkit: { messageHandlers: { miniccPiP: { postMessage: message => messages.push(message) } } },
    };
    function video() {
        return {
            nodeType: 1, isConnected: true, localName: 'video',
            paused: true, ended: false, webkitPresentationMode: 'inline',
            events: {}, addEventListener(type, callback) { this.events[type] = callback; },
            mode(mode) {
                this.webkitPresentationMode = mode;
                this.events.webkitpresentationmodechanged();
            },
        };
    }
    const first = video();
    const second = video();
    const document = {
        addEventListener() {},
        querySelectorAll() { documentsScanned++; return [first]; },
    };
    const context = vm.createContext({
        window, document, location: { host: 'example.org' }, crypto: { randomUUID },
        MutationObserver: class { constructor(callback) { observe = callback; } observe() {} },
        setTimeout, clearTimeout,
    });
    vm.runInContext(script, context);
    vm.runInContext(script, context);
    for (let i = 0; i < 100; i++) observe([{ addedNodes: [{ nodeType: 1, isConnected: true }] }]);
    const container = {
        nodeType: 1, isConnected: true, firstElementChild: second,
        querySelectorAll() { return [second]; },
    };
    observe([{ addedNodes: [container, second] }]);
    assert.equal(documentsScanned, 1);
    assert.equal(messages.filter(message => message.type === 'queryState').length, 1);
    window.__miniccPiPSpeed2x = true;
    first.defaultPlaybackRate = 1.25;
    first.playbackRate = 1.5;
    first.mode('picture-in-picture');
    assert.equal(first.defaultPlaybackRate, 2);
    assert.equal(first.playbackRate, 2);
    const owner = messages.at(-1);
    second.mode('fullscreen');
    second.mode('inline');
    assert.equal(messages.at(-1), owner);
    assert.equal(window.__miniccPiPOwner(), owner.documentToken + ':' + owner.videoToken);
    first.mode('inline');
    assert.equal(first.defaultPlaybackRate, 1.25);
    assert.equal(first.playbackRate, 1.5);
    document.pictureInPictureElement = first;
    first.events.enterpictureinpicture();
    assert.equal(window.__miniccPiPOwner(), owner.documentToken + ':' + owner.videoToken);
    document.pictureInPictureElement = null;
    first.events.leavepictureinpicture();
    assert.equal(window.__miniccPiPOwner(), '');
    first.mode('picture-in-picture');
    viewEvents.pagehide();
    assert.equal(window.__miniccPiPOwner(), '');
    assert.equal(messages.at(-1).active, false);
    return owner;
}
assert.notEqual(runFrame().documentToken, runFrame().documentToken);
console.log('Media script regression passed');
