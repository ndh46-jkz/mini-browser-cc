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

    let loads = 0, pauses = 0;
    const cold = {...video, currentSrc:'', paused:true, readyState:0, networkState:0,
        getAttribute: key => key === 'src' ? '/lazy' : null, load(){loads++}, pause(){pauses++}};
    videos.splice(0, videos.length, cold);
    assert.equal(await run('quick','cold',0,['lazy']), 'wait');
    assert.equal(await run('quick','cold'), 'settle');
    clock += 1000;
    assert.equal(await run('quick','cold'), 'play');
    assert.equal(await run('quick','cold'), 'wait');
    assert.equal(loads,1);
    await run('stopQuick','old');
    assert.equal(pauses,0);
    cold.currentSrc = 'https://example.test/lazy';
    cold.readyState = 4;
    assert.equal(await run('quick','cold'), 'wait');
    await run('stopQuick','cold');
    assert.equal(pauses,1);
    assert.equal(attempts,1);
    cold.currentSrc = '';
    cold.paused = true;
    cold.getAttribute = () => null;
    cold.children = [{localName:'source',type:'video/mp4',getAttribute:()=>'/movie'}];
    assert.equal(await run('quick','child'),'settle');
    clock += 1000;
    assert.equal(await run('quick','child'),'play');
    cold.currentSrc = 'https://example.test/movie';
    cold.currentTime += 1;
    assert.equal(await run('quick','child'),'sent');
    assert.equal(attempts,2);
    const mixed = await run('links','mixed');
    assert.equal(mixed.playing[0],1);
    assert.equal((await run('download','mixed')).url,cold.currentSrc);
    // Delayed start, paused blob player and standard PiP, including a
    // replacement after the selected source disappeared.
    let standard = 0;
    const blob = {...cold, currentSrc:'blob:https://example.test/session', paused:true, readyState:2,
        play(){ return Promise.resolve(); }, webkitSupportsPresentationMode:()=>false,
        requestPictureInPicture(){ standard++; return Promise.resolve(); }};
    cold.isConnected = false;
    videos.splice(0, videos.length, blob);
    assert.equal(await run('quick','child'),'changed');
    await run('stopQuick','child');
    assert.equal(await run('quick','child'),'settle');
    clock += 1000;
    assert.equal(await run('quick','child'),'play');
    clock += 2000;
    assert.equal(await run('quick','child'),'wait');
    blob.paused = false;
    blob.currentTime += .05;
    assert.equal(await run('quick','child'),'sent');
    assert.equal(standard,1);
    videos.splice(0);
    doc.getElementsByTagName = tag => tag === 'audio' ? [cold] : [];
    assert.equal(await run('quick','audio'),'wait');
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
    const tile = n => ({time:1,status:'valid',sig:[1],canvas:{...canvas,
        toDataURL:()=>'data:image/jpeg;base64,'+'x'.repeat(n)}});
    const noisy = env.state.shots = Array.from({length:16},()=>tile(230000));
    noisy[0] = tile(20000);
    noisy[1] = tile(400000);
    noisy[3] = tile(900000);
    const partial = JSON.parse(env.pack(120));
    assert.equal(partial.tiles[1].status,'valid');
    assert.equal(partial.tiles[3].status,'missing');
    assert.equal(noisy[3].canvas,undefined);
    noisy.forEach((shot,i)=>shot.jpeg=partial.tiles[i].jpeg);
    noisy[3] = tile(235000);
    const repaired = JSON.parse(env.pack(120));
    assert.equal(repaired.tiles[3].status,'valid');
    assert.equal(repaired.tiles[1].jpeg,partial.tiles[1].jpeg);
    assert.ok(repaired.tiles.reduce((n,t)=>n+t.jpeg.length,0)<=3800000);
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
