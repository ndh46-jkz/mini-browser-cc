// Node 22+, no npm dependencies. Optional argument points to build-models.sh output.
'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const {join, resolve} = require('node:path');
const {execFileSync} = require('node:child_process');
const cg = require('../../Tools/CleanGraph/core.js');
const models = process.argv[2] && resolve(process.argv[2]);
const id = () => crypto.randomUUID().toUpperCase();
const url = name => 'https://example.test/'+name;
const tab = (name, parent, extra={}) => ({id:id(),urlString:url(name),title:name,createdAt:11,
    groupRootID:parent?.id,...extra});
const home = () => tab('Home',null,{urlString:'minicc://home'});
const snapshot = (tabs,extra={}) => ({tabs,adBlockMode:'Nhẹ',checkedEntries:[],...extra});
const read = data => cg.read(new Blob([JSON.stringify(data)]));
const three = (...states) => Promise.all([0,1,2].map(i=>read(states[i]??snapshot([home()]))));
const byURL = (r,name) => r.state.tabs.find(t=>t.urlString===url(name));
const asBytes = async result => Buffer.from(await (await cg.pack(result)).arrayBuffer());

function restore(result,bytes) {
    const dir=fs.mkdtempSync(join(require('node:os').tmpdir(),'cg-'));
    try {
        const backup=join(dir,'test.miniccbackup'),expected=join(dir,'expected.json');
        fs.writeFileSync(backup,bytes);
        fs.writeFileSync(expected,JSON.stringify(result.state));
        console.log(execFileSync(join(models,'TARGET/run'),[backup,expected],{encoding:'utf8'}).trim());
    } finally { fs.rmSync(dir,{recursive:true}); }
}

test('raw URLs only, local UUIDs, supported edges and titles, clean export',async()=>{
    const a=tab('A'), b=tab('b',a,{title:'Đang tải…',groupTag:'Sách',wasAdopted:true,
        lastAccessedAt:222,tagIDs:[id()],note:'SECRET',prevTabID:id()});
    const detached=tab('b',null,{title:'Bài đọc',prevTabID:a.id,createdAt:99});
    const other=tab('a',null,{id:a.id});
    const states=await three(snapshot([a,b],{customGroups:['SECRET'],checkedEntries:[{id:id()}],
        extensions:['SECRET'],visitedHashes:{bad:1},vaultAssets:['SECRET'],media:['SECRET']}),
        snapshot([detached,other]),snapshot([tab('A#2'),tab('A?utm_source=x'),tab('a?x=1&x=2'),
            tab('a?x=2&x=1'),tab('é'),tab('e\u0301'),tab('text?q=two words'),tab('other',null,{urlString:'http://example.test/A'})]));
    const before=JSON.stringify(states);
    const result=cg.merge(states), child=byURL(result,'b');
    assert.equal(result.state.tabs.length,11);
    assert.equal(result.report.summary.children,1);
    assert.ok(result.report.similarURLs.some(list=>list.includes(url('A')) && list.includes(url('a'))));
    assert.equal(child.groupRootID,byURL(result,'A').id);
    assert.equal(child.groupTag,'Sách');
    assert.equal(child.wasAdopted,true);
    assert.equal(child.createdAt,11);
    assert.equal(child.title,'Bài đọc');
    assert.equal(byURL(result,'a').groupRootID,undefined);
    const data=await asBytes(result);
    assert(!data.includes('SECRET'));
    assert(!data.includes(a.id));
    assert.deepEqual(Object.keys(result.state).sort(),['activeTabID','adBlockMode','bookmarkFolders','bookmarks',
        'checkedEntries','tabMetadataVersion','tabs','tagCatalog','visitedHashes']);
    assert.deepEqual(Object.keys(child).sort(),['createdAt','groupRootID','groupTag','id','title','urlString','wasAdopted']);
    assert.equal(JSON.stringify(states),before);
    if(models) restore(result,data);
});

test('disagreement requires explicit choice, adoption belongs to the chosen edge',async()=>{
    const a=tab('a'), b=tab('b');
    const sources=await three(snapshot([a,tab('x',a,{groupTag:'A',wasAdopted:true})]),
        snapshot([b,tab('x',b,{groupTag:'B'})]));
    const first=cg.merge(sources);
    assert.equal(first.blocking.length,2);
    await assert.rejects(cg.pack(first),/xung đột/);
    const picks=new Map(first.report.choices.map(x=>[x.id,x.candidates[1].value]));
    const result=cg.merge(sources,{picks});
    assert.equal(result.blocking.length,0);
    assert.equal(byURL(result,'x').groupRootID,byURL(result,'b').id);
    assert.equal(byURL(result,'x').groupTag,'B');
    assert.equal(byURL(result,'x').wasAdopted,undefined);
    await cg.pack(result);
});

test('cross-source cycles and chains never invent a grandparent',async()=>{
    const a=tab('a'), b=tab('b');
    const sources=await three(snapshot([a,tab('b',a)]),snapshot([b,tab('a',b),tab('c',b)]));
    const first=cg.merge(sources);
    const picks=new Map(first.report.choices.map(x=>[x.id,x.candidates[0].value]));
    const cycle=cg.merge(sources,{picks});
    assert(cycle.blocking.length>0);
    await assert.rejects(cg.pack(cycle));
    picks.set(first.report.choices.find(x=>x.subject===url('a')).id,null);
    const result=cg.merge(sources,{picks});
    assert.equal(result.blocking.length,0);
    assert.equal(result.report.lostEdges.length,1);
    assert.equal(byURL(result,'c').groupRootID,undefined);
    assert.equal(byURL(result,'b').groupRootID,byURL(result,'a').id);
    await cg.pack(result);
});

test('confirmed pending close, stale child set and reversible preview',async()=>{
    const a=tab('a'), b=tab('b',a,{createdAt:1,wasAdopted:true}),c=tab('c',a),d=tab('d',a);
    const batch={ids:[a.id,d.id],confirmedChildren:[b.id,c.id,d.id]};
    const s=snapshot([a,b,c,d],{pendingTabCloses:[batch]});
    const src=await three(s);
    const result=cg.merge(src);
    assert.equal(result.report.pendingClosed.length,2);
    assert.equal(byURL(result,'c').groupRootID,byURL(result,'b').id);
    assert.equal(byURL(result,'b').wasAdopted,undefined);
    assert.equal(cg.merge(src,{keepPending:true}).state.tabs.length,4);
    batch.confirmedChildren.pop();
    assert.equal(cg.merge(await three(s)).state.tabs.length,4);
    delete batch.confirmedChildren;
    await assert.rejects(read(s),/xác nhận/);
});

test('drop unsupported URLs visibly, avoid literal credentials and self-edges',async()=>{
    const bad=tab('x',null,{urlString:'https://user:SECRET@example.test/'}),a=tab('a');
    const result=cg.merge(await three(snapshot([bad,tab('b',bad),a,tab('a',a),home()],
        {bookmarks:[tab('x',null,{urlString:'data:text/html,SECRET'})]})));
    assert.equal(result.report.lostEdges.length,2);
    assert.deepEqual(result.report.excluded.map(x=>x.kind).sort(),['Dấu trang','Home','Home','Home','Tab']);
    assert.equal(result.report.summary.children,0);
    assert(!JSON.stringify(result).includes('SECRET'));
});

test('per-parent bookmark placement, ties, missing ranks, name collisions, moved folder',async()=>{
    const f={id:id(),name:'F'}, g={id:id(),name:'G',sortOrder:-1};
    const sub={id:id(),parentID:f.id,name:'sub'};
    const link=(name,folder,sortOrder)=>({...tab(name),folderID:folder?.id,sortOrder});
    const sources=await three(snapshot([tab('a')],{bookmarkFolders:[f,sub,g],bookmarks:[
        link('x',f,2),link('y',g),link('z',f),link('w',f,1),link('x',f),link('x',sub),link('x')]}),
        snapshot([home()],{bookmarkFolders:[g,f,{...sub,parentID:g.id}],bookmarks:[link('x',f)]}));
    const result=cg.merge(sources);
    const [first,second]=result.state.bookmarkFolders;
    assert.equal(first.name,'G');
    assert.equal(second.name,'F');
    assert.equal(result.report.differentPaths.length,1);
    assert.equal(result.report.summary.folders,4);
    assert.equal(result.report.summary.collapsedLinks,2);
    assert.equal(result.report.summary.bookmarks,6);
    assert.deepEqual(result.state.bookmarks.filter(x=>x.folderID===second.id).map(x=>x.title),['z','w','x']);
    const ambiguous=await three(snapshot([tab('a')],{bookmarkFolders:[f,{...f,id:id()}]}),
        snapshot([home()],{bookmarkFolders:[{...f,id:id()}]}));
    const kept=cg.merge(ambiguous,{joinNames:true});
    assert.equal(kept.report.summary.folders,3);
    assert(kept.report.sameNames[0].ambiguous);
});

test('compatible partial orders, cyclic input with unrelated successor, visible order',async()=>{
    const seq=(...values)=>snapshot(values.map((name,i)=>tab(name,null,{createdAt:50-i})));
    const good=cg.merge(await three(seq('a','c'),seq('b','c'),seq('b','a')));
    assert.deepEqual(good.state.tabs.map(x=>x.title),['b','a','c']);
    const sources=await three(seq('z'),seq('a','b','z'),seq('b','a'));
    const result=cg.merge(sources);
    assert.deepEqual(result.state.tabs.map(x=>x.title),['a','b','z']);
    assert.deepEqual(cg.merge(sources,{prefer:2}).state.tabs.map(x=>x.title),['b','a','z']);
    assert.equal(result.report.orderChanges.filter(x=>x.context==='Mảng tab').length,1);
    assert(result.report.orderChanges.some(x=>x.context==='Các nhánh hiển thị'));
});

test('damaged inputs, foreign schema, orphan and cyclic graphs fail early',async()=>{
    const a=tab('a'),b=tab('b',a);
    const f={id:id(),name:'F'};
    for(const s of [snapshot([b]),snapshot([a,a]),snapshot([a,b,tab('c',b)]),
        snapshot([a],{bookmarkFolders:[{...f,parentID:f.id}]}),
        snapshot([a],{bookmarks:[{...a,folderID:id()}]}),snapshot([a],{tabMetadataVersion:99})])
        await assert.rejects(read(s));
    const bytes=await asBytes(cg.merge(await three(snapshot([a]))));
    for(const index of [0,13,bytes.length-43,bytes.length-40,bytes.length-1]) {
        const copy=Buffer.from(bytes);
        copy[index]^=1;
        await assert.rejects(cg.read(new Blob([copy])));
    }
    await assert.rejects(cg.read(new Blob([bytes.subarray(0,-4)])));
});

test('5,000 pages with 4,500 edges, opposite sequences',async()=>{
    const rows=[];
    for(let i=0;i<5000;i++) rows.push(tab(String(i),i%10?rows[i-i%10]:null,{createdAt:800000000+i}));
    const sources=await three(snapshot(rows),snapshot([...rows].reverse()));
    const result=cg.merge(sources);
    assert.equal(result.report.summary.children,4500);
    assert.equal(result.report.summary.collapsedTabs,5000);
    assert.deepEqual(result.state.tabs.map(x=>x.title),rows.map(x=>x.title));
    const data=await asBytes(result);
    if(models) restore(result,data);
});

test('historical Swift writers to actual 2.3.1 restore', {skip:!models},async()=>{
    const paths=['OLD/Documents/minibrowser_state.json','LAB/source.miniccbackup','ASTRA/source.miniccbackup'];
    const blobs=paths.map(p=>new Blob([fs.readFileSync(join(models,p))]));
    const sources=await Promise.all(blobs.map(cg.read));
    assert.deepEqual(sources.map(s=>s.info.schema),[null,5,6]);
    assert.deepEqual(sources.map(s=>s.info.skippedMembers),[null,1,1]);
    const raw=await Promise.all(['OLD','LAB','ASTRA'].map(name=>cg.read(new Blob([
        fs.readFileSync(join(models,name,'Documents/minibrowser_state.json'))]))));
    for(const joinNames of [false,true]) {
        const result=cg.merge(sources,{joinNames});
        const summary={tabs:4,children:3,groups:1,folders:joinNames?3:4,bookmarks:5,collapsedTabs:4,collapsedLinks:0};
        assert.deepEqual(result.report.summary,summary);
        assert.deepEqual(cg.merge(raw,{joinNames}).report.summary,summary);
        const row=result.state.tabs.find(x=>x.groupTag==='Đang đọc');
        assert.equal(row.title,'Bài đọc');
        assert.equal(row.urlString,'https://test.example/%C4%90?v=%2F&v=1#A');
        assert.equal(row.groupRootID,result.state.tabs.find(x=>x.title==='Tài liệu').id);
        const data=await asBytes(result);
        assert(!data.includes('NOT_IN_EXPORT') && !data.includes('vault-only'));
        assert.equal((await cg.read(new Blob([data]))).info.skippedMembers,0);
        restore(result,data);
    }
});
