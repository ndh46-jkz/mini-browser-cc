// Node + Playwright + ffmpeg. No external fixtures or credentials.
const fs = require('node:fs');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const {execFileSync: run} = require('node:child_process');
const {chromium} = require('playwright');
const root = 'MiniBrowserCC/Resources/HLS/';
const dir = fs.mkdtempSync(require('node:os').tmpdir() + '/mini-media-');
(async () => {
    run('ffmpeg', ['-v','error','-f','lavfi','-i','testsrc2=size=320x180:rate=24',
        '-f','lavfi','-i','sine','-t','6','-c:v','libx264','-g','48','-c:a','aac',
        '-hls_time','2',dir+'/test.m3u8']);
    const env = vm.createContext({});
    for (const file of ['mux-7.1.1.js','Transmux.js'])
        vm.runInContext(fs.readFileSync(root+file,'utf8'),env);
    const movie = dir+'/video.mp4';
    for (let i=0;i<3;i++)
        fs.appendFileSync(movie,env.convert(new Uint8Array(fs.readFileSync(dir+'/test'+i+'.ts'))));
    const streams = JSON.parse(run('ffprobe',['-v','error','-show_entries','stream=codec_name,duration',
        '-of','json',movie])).streams;
    assert.deepEqual(streams.map(s=>s.codec_name).sort(),['aac','h264']);
    assert(streams.every(s=>Math.abs(+s.duration - 6)<0.15));
    run('ffmpeg',['-v','error','-i',movie,'-vf','fps=3',dir+'/%d.jpg']);
    const tiles = Array.from({length:16},(_,i)=>({time:6*(.05+.93*i/15),status:'valid',
        jpeg:'data:image/jpeg;base64,'+fs.readFileSync(dir+'/'+(i+1)+'.jpg','base64')}));
    const browser = await chromium.launch({executablePath:process.env.CHROMIUM||'/usr/bin/chromium'});
    try {
        const page = await browser.newPage();
        await page.setContent('<video id="v"></video>');
        await page.addScriptTag({path:'MiniBrowserCC/CCCLBCapture.js'});
        const result = await page.evaluate(async tiles => {
            let last;
            window.webkit = {messageHandlers:{ccclb:{postMessage:m=>last=m}}};
            await window.ccclbCapture.start('', 'MP4', 16, 30000, false, {
                retain:true, local:true, nativeTiles:true, layout:'landscape', inset:-1,
                seed: JSON.stringify({tiles,duration:6,box:[0,0,1,1]})
            });
            return {phase:last.phase, frames:last.report?.frames, size:last.tiles?.length,
                signature:last.tiles && JSON.parse(last.tiles).tiles[0].sig?.length};
        },tiles);
        assert.equal(result.phase,'result');
        assert.equal(result.frames.filter(f=>f.status==='valid').length,16);
        assert.equal(result.signature,32*18*4);
        assert(result.size < 4000000);
        console.log('H.264/AAC TS to MP4, duration and offline 16-tile composition PASS');
    } finally { await browser.close(); }
})().finally(()=>fs.rmSync(dir,{recursive:true,force:true}));
