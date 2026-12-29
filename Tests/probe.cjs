const vm = require('node:vm'), assert = require('node:assert/strict')
const script = require('node:fs').readFileSync('App/Probe.js','utf8')
async function test(delay,blocked) {
  const events=[],intervals=[],timeouts=[],listeners={}
  const video = {isConnected:true,currentSrc:'https://media.invalid/x.mp4?secret',readyState:4,
    getBoundingClientRect:()=>({width:300,height:200}),addEventListener:(n,f)=>listeners[n]=f,
    play:()=>blocked?Promise.reject({name:'NotAllowedError'}):Promise.resolve(),
    webkitSupportsPresentationMode:()=>true,webkitSetPresentationMode:()=>{},currentTime:0,videoWidth:300}
  const ctx={crypto:require('node:crypto').webcrypto,navigator:{},document:{hidden:false,
    querySelectorAll:()=>[video],addEventListener(){}},setInterval:f=>intervals.push(f),clearInterval(){},
    setTimeout:f=>timeouts.push(f),webkit:{messageHandlers:{lab:{postMessage:e=>events.push(e)}}}}
  vm.runInNewContext(script,ctx)
  intervals[0]()
  const token=events.at(-1).token
  assert(token)
  assert.equal(ctx.lab('stale',0,'play',false),false)
  const old = video.currentSrc
  video.currentSrc = 'https://media.invalid/new.mp4'
  assert.equal(ctx.lab(token,1,'play',false),false)
  video.currentSrc = old
  assert(ctx.lab(token,1,'play',delay))
  if(delay){ assert(!events.some(e=>e.event==='playCall')); timeouts.shift()() }
  await new Promise(setImmediate)
  assert.equal(events.at(-1).event,blocked?'playError':'playResolved')
  if(blocked){assert.equal(events.at(-1).value,1);return}
  video.currentTime=1
  intervals[1]()
  assert.equal(events.at(-1).event,'advanced')
  ctx.lab(token,1,'pip',false)
  assert.equal(events.at(-1).event,'webkitReturned')
  assert(!events.some(e=>e.event==='entered'))
  video.webkitPresentationMode='picture-in-picture'
  listeners.webkitpresentationmodechanged()
  assert.equal(events.at(-1).event,'entered')
  video.webkitPresentationMode='inline'
  intervals[1]()
  assert.equal(events.at(-1).event,'left')
}
Promise.all([test(false,false),test(true,false),test(true,true)]).then(()=>console.log('Probe OK'))
