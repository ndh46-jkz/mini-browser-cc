// Real decoding with a synthetic fatal HLS event after frame 10. Local fixture only.
const assert = require('node:assert/strict');
const { chromium } = require('playwright');
const fs = require('node:fs');

(async () => {
    const browser = await chromium.launch({ executablePath: process.env.CHROMIUM || '/usr/bin/chromium',
        args: ['--autoplay-policy=no-user-gesture-required'] });
    const host = require('node:http').createServer((_, res) => {
        res.writeHead(200, { 'Content-Type':'text/html' });
        res.end(`<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; media-src http: blob:; connect-src http:">
            <video id="v" playsinline muted></video>`);
    });
    await new Promise(resolve => host.listen(0, '127.0.0.1', resolve));
    try {
        async function attempt(seed, local = false) {
            const page = await browser.newPage();
            await page.goto('http://127.0.0.1:' + host.address().port);
            if (!local) await page.evaluate(fs.readFileSync('MiniBrowserCC/Resources/HLS/ccclb-hls-1.5.20.js','utf8'));
            await page.evaluate(fs.readFileSync('MiniBrowserCC/CCCLBCapture.js','utf8'));
            const result = await page.evaluate(async ({seed,local}) => {
                const events = [];
                let engine;
                if (!local) window.Hls = class extends window.Hls {
                    constructor(config) { super(config); engine = this; }
                };
                window.webkit = { messageHandlers: { ccclb: { postMessage: msg => {
                    events.push(msg);
                    if (!seed && msg.phase === 'progress' && msg.completed === 10) {
                        for (let n = 0; n < 3; n++) engine.trigger(Hls.Events.ERROR, {
                            details:'fragLoadError', fatal:true, type:Hls.ErrorTypes.NETWORK_ERROR, response:{ code:404 }
                        });
                    }
                } } } };
                await window.ccclbCapture.start(local ? '' : 'http://127.0.0.1:8765/fixture.m3u8',
                    'HLS',16,95000,true,{strict:true, relaxed:true, trace:true, retain:true, seed, local, inset:local ? 0.08 : -1});
                const last = events.at(-1);
                if (last.jpeg) {
                    const image = new Image();
                    image.src = 'data:image/jpeg;base64,' + last.jpeg;
                    await image.decode();
                    delete last.jpeg;
                }
                return {last, check: events.find(e=>e.name==='anchorCheck'), seeks:events.filter(e => e.name === 'seek').map(e => e.a),
                    engines: events.filter(e => e.phase === 'engine').length};
            }, {seed,local});
            await page.close();
            console.log(result.check, result.last.phase, result.last.code, result.last.report?.interruption, result.seeks);
            return result;
        }
        const {last} = await attempt('');
        assert.equal(last.report.http,404);
        assert.equal(last.report.interruption,'segment');
        assert.equal(last.report.frames.filter(f=>f.status==='valid').length,10);
        assert(last.tiles && last.tiles.length <= 4000000);
        const offline = await attempt(last.tiles,true);
        assert.equal(offline.engines,0);
        assert.deepEqual(offline.last.report.frames,last.report.frames);
        assert.deepEqual(offline.seeks,[]);
        const repaired = await attempt(last.tiles);
        assert.deepEqual(repaired.seeks,[11,12,13,14,15,16]);
        assert.deepEqual(repaired.last.report.frames.slice(0,10),last.report.frames.slice(0,10));
        assert(repaired.last.report.frames.every(f=>f.status==='valid'));
        const changed = JSON.parse(last.tiles);
        changed.duration += 1;
        assert.equal((await attempt(JSON.stringify(changed))).last.code,'sourceChanged');
        console.log('Partial, offline crop, repair, changed duration PASS');
    } finally { host.close(); await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
