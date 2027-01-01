// Run with Playwright, Chromium and the local Tests/MediaRuntime/serve.py server.
const { chromium } = require('playwright');
const fs = require('node:fs');
const assert = require('node:assert/strict');
const read = file => fs.readFileSync('MiniBrowserCC/' + file, 'utf8');

(async () => {
    const browser = await chromium.launch({ executablePath: process.env.CHROMIUM || '/usr/bin/chromium',
        args: ['--autoplay-policy=no-user-gesture-required'] });
    const host = require('node:http').createServer((_, res) => {
        res.writeHead(200, { 'Content-Type':'text/html' });
        res.end(`<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; media-src https: http: blob:; connect-src https: http:">
            <video id="v" playsinline muted></video>`);
    });
    await new Promise(resolve => host.listen(0, '127.0.0.1', resolve));
    try {
        for (const [version, progressive, denied] of [
            [null,false,false], ['1.5.20',false,false], ['1.5.20',true,false],
            ['1.7.5',false,false], ['1.7.5',true,false], ['1.5.20',false,true],
            ['1.5.20',false,403], ['1.5.20',false,200]
        ]) {
            const page = await browser.newPage();
            if (typeof denied === 'number') {
                await page.route('**/denied.m3u8*', route => route.fulfill({
                    status: denied, headers: { 'Access-Control-Allow-Origin':'*' },
                    contentType: 'text/html', body: '<html>invalid playlist</html>'
                }));
            }
            await page.goto('http://127.0.0.1:' + host.address().port);
            if (version) await page.evaluate(read('Resources/HLS/ccclb-hls-' + version + '.js'));
            await page.evaluate(read('CCCLBCapture.js'));
            const events = await page.evaluate(async ({ version, progressive, denied }) => {
                const messages = [];
                window.webkit = { messageHandlers: { ccclb: { postMessage: x => messages.push(x) } } };
                const path = denied ? 'denied.m3u8' : version ? 'fixture.m3u8' : 'flower.mp4';
                await window.ccclbCapture.start('http://127.0.0.1:8765/' + path + '?canary=secret',
                    version ? 'HLS' : 'MP4', 16, 85000, !!version,
                    { strict:true, relaxed:true, trace:true, progressive, loadMs:10000 });
                const end = messages.at(-1);
                if (end.jpeg) {
                    const img = new Image();
                    img.src = 'data:image/jpeg;base64,' + end.jpeg;
                    await img.decode();
                    end.width = img.naturalWidth;
                    delete end.jpeg;
                }
                return messages;
            }, { version, progressive, denied });
            const end = events.at(-1);
            const valid = end.report?.frames.filter(f => f.status === 'valid').length;
            console.log({ version, progressive, denied, valid, phase:end.phase, code:end.code, width:end.width });
            assert(!JSON.stringify(events).includes('canary'));
            assert.equal(events.filter(e => ['result','failure'].includes(e.phase)).length, 1);
            assert.equal(events.find(e => e.phase === 'engine')?.version, version || '');
            if (denied) {
                assert.equal(end.phase, 'failure');
                const errors = events.filter(e => e.name === 'manifest' && e.detail);
                if (denied === 200) assert(errors.some(e => e.detail === 'ParsingError'), JSON.stringify(errors));
                else assert(errors.some(e => e.a === (denied === 403 ? 403 : 0)), JSON.stringify(errors));
            } else {
                assert.equal(end.phase, 'result', JSON.stringify(events.slice(-5)));
                assert(end.width > 0);
                assert.equal(valid, 16);
            }
            await page.close();
        }
    } finally { host.close(); await browser.close(); }
})().catch(e => { console.error(e); process.exitCode = 1; });
