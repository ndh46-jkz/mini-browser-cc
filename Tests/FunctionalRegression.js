const fs = require('node:fs');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const load = file => fs.readFileSync('MiniBrowserCC/' + file, 'utf8');
const discovery = load('CCCLBDiscovery.js').replace('// QUICK_PLAYBACK_HOOK', load('QuickPiP.js'));

async function playback() {
    let clock = 0, attempts = 0, plays = 0;
    const video = {
        currentSrc: 'https://example.test/ad.mp4', isConnected:true, ended:false, paused:true, currentTime:0,
        videoWidth:1280, videoHeight:720, readyState:0, duration:10, children:[],
        play() { ++plays; this.paused = false; return Promise.resolve(); },
        webkitSupportsPresentationMode: () => true, webkitSetPresentationMode() { attempts++; },
        getAttribute: () => null, hasAttribute: () => false, seekable: {length:0}
    };
    const videos = [video];
    const href = 'https://example.test/page';
    const doc = { URL:href, baseURI:href, getElementsByTagName: tag => tag === 'video' ? videos : [],
        createTreeWalker: () => ({ nextNode: () => null }) };
    const env = { URL, document:doc, location:{href}, history:{length:1}, performance:{ now: () => clock },
        setTimeout(fn, ms) { if (ms < 5000) queueMicrotask(fn); return 0; }, clearTimeout() {} };
    env.window = env.top = env;
    env.performance.getEntriesByType = () => [];
    const run = vm.runInNewContext('(async function(mode,token="id",selection=0,blockedPatterns=[], directType=""){'+discovery+'})',env);
    assert.equal(await run('quick'),'settle');
    clock = 1300;
    assert.equal(await run('quick'),'settle');
    video.currentSrc = 'https://example.test/full.mp4?t=%2f&t=1';
    video.duration = 160;
    assert.equal(await run('quick'),'settle');
    clock = 2300;
    assert.equal(await run('quick'),'play');
    clock = 2900;
    assert.equal(await run('quick'),'wait');
    assert.equal(attempts,0);
    video.readyState = 3;
    video.currentTime = 3;
    video.seeking = true;
    assert.equal(await run('quick'),'wait');
    video.seeking = false;
    assert.equal(await run('quick'),'sent');
    assert.equal(await run('quick'),'sent');
    assert.equal(attempts,1);
    assert.equal(plays,1);
    videos.unshift({...video, currentSrc:'https://example.test/other.mp4', duration:1200, paused:true});
    const result = await run('links');
    assert.equal(result.urls[0],video.currentSrc);
    assert.equal((await run('download')).url,video.currentSrc);
    video.currentSrc = 'https://example.test/replaced.mp4';
    assert.equal(await run('download'),null);
    assert.equal(await run('quick','next'),'settle');
    clock += 1000;
    assert.equal(await run('quick','next'),'play');
    video.currentSrc = 'https://example.test/changed.mp4';
    assert.equal(await run('quick','next'),'changed');
    assert.equal(attempts,1);
}

function grid() {
    const script = load('CCCLBCapture.js');
    const part = script.slice(script.indexOf('    function crop('), script.indexOf('    async function restore('));
    const drawings = [], labels = [];
    const ctx = {fillRect(){},fillText(...args){labels.push(args)},drawImage(...args){drawings.push(args)}};
    const grid = {getContext: () => ctx, toDataURL: () => 'data:image/jpeg;base64,AA=='};
    const env = {state:{box:[.1,.1,.8,.8]}, document:{createElement(){return grid}},
        lab:{retain:true}, mark(){}, clearCanvas(){}, fail(s){throw Error(s)}};
    vm.runInNewContext('let grid;'+part,env);
    const canvas = {width:640,height:360,toDataURL(type,q) {
        return 'data:image/jpeg;base64,'+'a'.repeat(Math.floor(q*380000));
    }};
    for (const count of [12,16]) {
        for (const layout of ['landscape','portrait','embedded']) {
            drawings.length = labels.length = 0;
            env.lab.layout = layout;
            env.lab.inset = 0;
            const shots = env.state.shots = Array.from({length:count},(_,i)=>i===2 ?
                {time:i,status:'missing'}:{time:i,status:'valid',sig:[i],canvas});
            const before = JSON.parse(env.pack(120));
            assert.equal(before.tiles.length,count);
            for (let i=0; i<count; i++) if (i!==2) shots[i].jpeg = before.tiles[i].jpeg;
            shots[2] = {time:2,status:'valid',sig:[2],canvas};
            const after = JSON.parse(env.pack(120));
            assert.equal(after.tiles.length,count);
            assert.ok(after.tiles.reduce((n,t)=>n+t.jpeg.length,0)<=3800000);
            assert.equal(after.tiles[0].jpeg,before.tiles[0].jpeg);
            shots[2] = before.tiles[2];
            env.compose(shots);
            assert.equal(drawings.length,count-1);
            assert.equal(labels.filter(([text])=>text==='THIẾU').length,1);
            const positions = labels.filter(([text])=>text.includes('|'));
            const cols = layout==='landscape'?4:layout==='portrait'?count/2:6;
            assert.equal(positions[cols][1],positions[0][1]);
            assert.ok(positions[cols][2]>positions[0][2]);
            assert.equal(positions.length,count);
            assert.equal(new Set(positions.map(x=>x[2])).size,Math.ceil(count/cols));
            assert.ok(grid.width*grid.height<=3500000);
            if (layout==='embedded') {
                assert.deepEqual([...env.crop(canvas)],[218.75,0,202.5,360]);
                env.lab.inset=.15;
                const [x,y,w,h]=env.crop(canvas);
                assert.equal(x+w/2,320);
                assert.equal(y+h/2,180);
                assert.ok(Math.abs(w/h-9/16)<1e-8 && Math.abs(h-252)<1e-8);
            }
        }
    }
}

function banner() {
    const src = load('Models.swift');
    const js = src.slice(src.indexOf('            window.__miniMediaStop?.()'),src.indexOf('        })();',src.indexOf('window.__miniMediaStop?.()')));
    let observer, hidden=false, paused=0;
    const video={localName:'video',nodeType:1,src:'HTTPS://example.test/AD.mp4',getAttribute(){return this.src},
        toggleAttribute(_,value){hidden=value}, removeAttribute(){hidden=false},pause(){paused++}};
    const env={window:{},patterns:['ad.mp4'],MutationObserver:class{
        constructor(fn){observer=fn} observe(){} disconnect(){observer=null}
    },document:{documentElement:{appendChild(){}},createElement:()=>({remove(){}}),
        querySelectorAll:()=>[video],addEventListener(){},removeEventListener(){}}};
    const install=()=>vm.runInNewContext('(function(){'+js+'})();',env);
    install();
    assert.ok(hidden && paused===1);
    video.src='https://example.test/main.mp4';
    observer([{target:video,addedNodes:[]}]);
    assert.equal(hidden,false);
    video.src='https://example.test/ad.mp4';
    observer([{target:{},addedNodes:[video]}]);
    assert.equal(hidden,true);
    env.patterns=[];
    install();
    assert.equal(hidden,false);
    assert.equal(observer,null);
}
(async()=>{await playback(); grid(); banner(); console.log('Mounted-request policy, exact link, grid budgets, repair identity, layouts and banner lifecycle passed (JS doubles)')})()
    .catch(error=>{console.error(error.message.slice(0,300));process.exitCode=1});
