// Isolated browser core only. Use trusted local SCTB source and synthetic media.
const {chromium}=require('playwright');
const fs=require('node:fs'), http=require('node:http'), path=require('node:path');
const read=p=>fs.readFileSync(p,'utf8');
const [dir,old,sctb]=process.argv.slice(2);
const reference=read(sctb);
const cases={
  '257':read(old), '260':read('MiniBrowserCC/CCCLBCapture.js'),
  SCTB:reference.slice(reference.indexOf('function startJob('), reference.indexOf('async function main('))
};
let delay=0, bytes=0, requests=0;
const server=http.createServer((req,res)=>{
 const name=path.basename(req.url);
 if(!/^(flower\.mp4|fixture\.m3u8|fixture\d+\.ts)$/.test(name)) {
   res.setHeader('Content-Type','text/html');return res.end('<video id="v" muted playsinline></video>');
 }
 const body=fs.readFileSync(path.join(dir,name)), range=/^bytes=(\d+)-(\d*)$/.exec(req.headers.range||'');
 const start=range?Number(range[1]):0, end=range?.[2]?Number(range[2]):body.length-1;
 const output=body.subarray(start,end+1);
 res.setHeader('Cache-Control','public,max-age=120');
 res.setHeader('Accept-Ranges','bytes');
 res.setHeader('Content-Type',name.endsWith('ts')?'video/mp2t':name.endsWith('mp4')?'video/mp4':'application/vnd.apple.mpegurl');
 if(range){res.statusCode=206;res.setHeader('Content-Range','bytes '+start+'-'+end+'/'+body.length)}
 requests++;
 setTimeout(()=>{if(!res.destroyed){bytes+=output.length;res.end(output)}},delay);
});
(async()=>{
 const browser=await chromium.launch({executablePath:process.env.CHROMIUM||'/usr/bin/chromium',args:['--autoplay-policy=no-user-gesture-required']});
 await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
 try {
 for (const kind of ['HLS','MP4']) for (delay of [0,200]) for(const [id,script] of Object.entries(cases)){
   const context=await browser.newContext();
   for(const warm of [false,true]){
     const page=await context.newPage();
     await page.goto('http://127.0.0.1:'+server.address().port);
     if(kind==='HLS') await page.addScriptTag({path:'MiniBrowserCC/Resources/HLS/ccclb-hls-1.5.20.js'});
     await page.addScriptTag({content:script});
     bytes=requests=0;
     const result=await page.evaluate(async({kind,id})=>{
       const url=location.origin+(kind==='HLS'?'/fixture.m3u8':'/flower.mp4');
       const begin=performance.now(), elapsed=()=>Math.round(performance.now()-begin);
       let first,valid=0,error;
       if(id==='SCTB'){
         const options={count:12,startPct:5,endPct:98,url,loadMs:10000,frameMs:9000,crop:true,tileW:320,quality:.6,portrait:1,ratio:2};
         startJob(options);
         while(!window.__cc.done && elapsed()<90000){
           if(window.__cc.shots.some(s=>s?.sure&&!s.black&&s.twin<0)) first??=elapsed();
           await new Promise(r=>setTimeout(r,10));
         }
         const report=JSON.parse(finishJob(options));
         valid=report.frames.filter(f=>f.sure&&!f.black&&f.twin<0).length;
         error=report.error;
       }else{
         let end;
         window.webkit={messageHandlers:{ccclb:{postMessage:m=>{if(m.name==='valid')first??=elapsed();end=m}}}};
         await window.ccclbCapture.start(url,kind,12,90000,kind==='HLS',
           {auto:id==='260',retain:true,strict:true,trace:true,progressive:false,relaxed:true,layout:'auto',inset:-1});
         valid=end.report?.frames.filter(f=>f.status==='valid').length??0;
         error=end.code;
       }
       return {first,valid,ms:elapsed(),error};
     },{kind,id});
     console.log(JSON.stringify({kind,delay,id,warm,...result,requests,bytes}));
     await page.close();
   }
   await context.close();
 }
 }finally{server.close();await browser.close()}
})().catch(e=>{console.error(e);process.exit(1)});
