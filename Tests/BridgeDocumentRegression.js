// Run with node Tests/BridgeDocumentRegression.js. Mock WebKit transport only.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync('MiniBrowserCC/BridgeManager.swift', 'utf8');
const start = source.indexOf('(([origin, documentID, environment]) =>');
const end = source.indexOf('})(\\(context));', start);
assert(start >= 0 && end > start);
const inject = source.slice(start, end) + '})(context);';
const queue = [];
const handler = { postMessage(body) { assert.equal(this, handler); queue.push(body); } };
const origin = 'https://example.test';
const window = { webkit: { messageHandlers: { miniCCBridge: handler } } };
const page = vm.createContext({window, location: {origin}});
function install(id) {
    page.context = [origin, id, {}];
    vm.runInContext(inject, page);
}
install('first');
const send = handler.postMessage;
const request = {id: '1', action: 'ping', payload: {}};
handler.postMessage(request);
install('next');
send(request);
handler.postMessage({...request, documentID: 'first'});
assert.deepEqual(queue.map(message => message.documentID), ['first', 'first', 'next']);
assert.equal(request.documentID, undefined);
page.location.origin = 'https://other.test';
assert.throws(() => install('other'), /origin changed/);
assert.equal(window.__miniCCDocumentID, 'next');
console.log('Bridge document stamping passed');
