// CleanGraph 2.3.1. No storage, networking or UI dependencies.
'use strict';
const CleanGraph = (() => {
const versions = ['1.4.0.5', '6.6.6', '2.0.0.1'];
const enc = new TextEncoder();
const dec = new TextDecoder('utf-8', {fatal:true});
const MiB = 1024 * 1024, stateLimit = 64 * MiB;
const scope = 'MiniCC browser snapshot and committed MCV assets';
const exclusions = ['Extension scripts, storage and grants', 'WebKit website data',
    'Keychain, security-scoped bookmarks and diagnostics preferences',
    'Legacy Basecore, diagnostics, caches, transaction journals and older snapshots'];
const key = (...a) => JSON.stringify(a);
const newID = () => crypto.randomUUID().toUpperCase();
const now = () => Date.now()/1000 - 978307200;
const check = (ok, msg) => { if (!ok) throw Error(msg); };
const list = (x, name) => {
    if (x == null) return [];
    check(Array.isArray(x), 'Sai danh sách ' + name);
    return x;
};
const uuid = x => {
    check(typeof x === 'string' && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(x), 'UUID không hợp lệ.');
    return x.toUpperCase();
};
const ref = x => x == null ? null : uuid(x);
const str = (x, name) => {
    check(typeof x === 'string' && !/[\uD800-\uDFFF]/u.test(x), 'Sai chuỗi ' + name);
    return x;
};
function put(map, k, value) {
    if (!map.has(k)) map.set(k, []);
    map.get(k).push(value);
}
const hash = async data => btoa(String.fromCharCode(...new Uint8Array(await crypto.subtle.digest('SHA-256', data))));
const slice = async (file, start, end) => new Uint8Array(await file.slice(start,end).arrayBuffer());
const encode = x => enc.encode(JSON.stringify(x));
function parse(bytes) {
    try { return JSON.parse(dec.decode(bytes)); }
    catch { throw Error('JSON hỏng hoặc không phải UTF-8. Hãy kiểm tra bản sao.'); }
}

// MINICCB1, DataBackup.swift. Only the browser member is consumed. Seek
// over the Vault members, even on large exports. Never decode media here.
async function read(file) {
    check(crypto.subtle && crypto.randomUUID, 'Hãy mở tệp cục bộ bằng Edge hoặc Chrome mới.');
    let bytes, manifest;
    if (file.size >= 8 && (await slice(file,0,8)).every((v,i)=>v==='MINICCB1'.charCodeAt(i))) {
        check(file.size > 48 && file.size <= 32*1024*MiB, 'Kích thước MINICCB1 không hợp lệ.');
        const tail = await slice(file,-40);
        const n = Number(new DataView(tail.buffer).getBigUint64(32));
        check(n > 0 && n <= 4*MiB && n+48 < file.size, 'Độ dài manifest sai.');
        const m = await slice(file,-40-n,-40);
        check(await hash(m) === btoa(String.fromCharCode(...tail.slice(0,32))), 'Sai SHA-256 manifest.');
        manifest = parse(m);
        const {version,browserSchema,mcvVersion,inventory} = manifest;
        check(typeof manifest.appVersion==='string' && typeof manifest.appBuild==='string' &&
            version===1 && mcvVersion===2 && [1,2,3,5,6].includes(browserSchema) &&
            manifest.scope === (browserSchema===6 ? 'MiniCC browser and local media' : scope) &&
            JSON.stringify(manifest.exclusions)===JSON.stringify(exclusions), 'Không hỗ trợ định dạng sao lưu này.');
        check(Array.isArray(inventory) && inventory.length>=1 && inventory.length<=20001 &&
            inventory[0].asset==null && inventory[0].bytes<=stateLimit, 'Sai mục dữ liệu trình duyệt.');
        const ids = new Set();
        let payload = 0;
        inventory.forEach((entry,i)=>{
            check(Number.isSafeInteger(entry.bytes) && entry.bytes>0 && entry.bytes<=file.size &&
                typeof entry.sha256==='string' && /^[a-zA-Z0-9+/]{43}=$/.test(entry.sha256), 'Sai inventory.');
            if (i) ids.add(uuid(entry.asset));
            payload += entry.bytes;
        });
        check(ids.size===inventory.length-1 && payload===file.size-48-n, 'Thiếu dữ liệu hoặc trùng mục sao lưu.');
        bytes = await slice(file,8,8+inventory[0].bytes);
    } else {
        check(!/\.miniccbackup$/i.test(file.name||''), 'Sai chữ ký MINICCB1.');
        check(file.size>0 && file.size<=stateLimit, 'JSON trống hoặc quá 64 MiB.');
        bytes = await slice(file,0,file.size);
    }
    const digest = await hash(bytes);
    if (manifest) check(digest===manifest.inventory[0].sha256, 'Sai SHA-256 dữ liệu trình duyệt.');
    const state = parse(bytes);
    check(state && Array.isArray(state.tabs) && state.tabs.length && Array.isArray(state.checkedEntries)
        && typeof state.adBlockMode==='string', 'Cần minibrowser_state.json hoặc .miniccbackup của MiniCC.');
    const schema = state.tabMetadataVersion ?? null;
    check([null,1,2,3,5,6].includes(schema), 'Schema chưa hỗ trợ.');
    if (manifest) check(schema===manifest.browserSchema && !state.pendingTabCloses?.length &&
        !state.vaultReservations?.length, 'Schema hoặc giao dịch trong backup không hợp lệ.');
    const pages = list(state.tabs,'tabs').map(t=>({
        id:uuid(t.id), url:str(t.urlString,'URL'), title:str(t.title,'title'), parent:ref(t.groupRootID),
        group:t.groupTag==null ? null : str(t.groupTag,'groupTag'), adopted:t.wasAdopted===true, date:t.createdAt
    }));
    const rank = x => {
        check(x==null || Number.isSafeInteger(x), 'sortOrder không phải số nguyên an toàn.');
        return x;
    };
    const folders = list(state.bookmarkFolders,'bookmarkFolders').map(f=>({
        id:uuid(f.id), name:str(f.name,'name'), parent:ref(f.parentID), rank:rank(f.sortOrder)
    }));
    const links = list(state.bookmarks,'bookmarks').map(b=>({
        id:uuid(b.id), title:str(b.title,'title'), url:str(b.urlString,'URL'), parent:ref(b.folderID), rank:rank(b.sortOrder)
    }));
    const pending = list(state.pendingTabCloses,'pendingTabCloses').map(b=>{
        check(Array.isArray(b.ids) && Array.isArray(b.confirmedChildren), 'Lệnh chờ đóng thiếu thông tin xác nhận.');
        return {ids:b.ids.map(uuid), children:new Set(b.confirmedChildren.map(uuid))};
    });
    validate(pages,folders,links);
    return {pages,folders,links,pending,info:{schema,digest,packageVersion:manifest?.appVersion,
        build:manifest?.appBuild, skippedMembers:manifest ? manifest.inventory.length-1 : null,
        tabs:pages.length,children:pages.filter(t=>t.parent).length,groupedTabs:pages.filter(t=>t.group?.trim()).length,
        folders:folders.length,bookmarks:links.length,pending:pending.length}};
}

function validate(pages,folders,links) {
    const ids = rows => {
        const map = new Map(rows.map(t=>[t.id,t]));
        check(map.size===rows.length,'Trùng UUID trong cùng danh sách. Cần xem lại nguồn.');
        return map;
    };
    const tabs=ids(pages), tree=ids(folders);
    ids(links);
    for (const t of pages) {
        check(Number.isFinite(t.date),'Thiếu createdAt của tab.');
        check(!t.parent || (tabs.has(t.parent) && !tabs.get(t.parent).parent),'Tab thiếu mẹ, có chu trình hoặc quá hai tầng.');
    }
    for (const f of folders) {
        let depth=0, x=f.id;
        while (x) {
            check(tree.has(x) && ++depth<=128,'Cây dấu trang thiếu cha, có chu trình hoặc sâu quá 128.');
            x=tree.get(x).parent;
        }
    }
    check(links.every(b=>!b.parent || tree.has(b.parent)), 'Dấu trang trỏ đến thư mục không tồn tại.');
}

// Match makeClosePlan at launch. Only accept a staged branch if the
// recorded child set still matches. Never use prevTabID for parentage.
function project(source,keepPending) {
    const rows=source.pages.map(t=>({...t}));
    if (!source.pending.length || keepPending) return rows;
    const live=new Map(rows.map(t=>[t.id,t])), children=new Map();
    for(const t of rows) if(t.parent) put(children,t.parent,t.id);
    for(const {ids:[id,...rest],children:approved} of source.pending) {
        const tab=live.get(id), kids=children.get(id)||[];
        if(!tab || kids.length!==approved.size || !kids.every(x=>approved.has(x))) continue;
        if(tab.parent) children.set(tab.parent,children.get(tab.parent).filter(x=>x!==id));
        live.delete(id);
        const closed=new Set(rest);
        const left=kids.filter(x=>!closed.has(x));
        for(const x of kids) if(closed.has(x)) live.delete(x);
        children.delete(id);
        if(left.length) {
            const first=left.sort((a,b)=>live.get(a).date-live.get(b).date || (a<b?-1:1))[0];
            for(const x of left) live.get(x).parent=x===first?null:first;
            children.set(first,left.slice(1));
            live.get(first).adopted=false;
        }
    }
    return [...live.values()];
}
function forReview(raw) {
    // Rejected URLs can contain literal credentials or an entire data URI.
    if (/^[^:]+:\/\/[^/?#]*@/.test(raw)) return '[Đã ẩn URL chứa thông tin đăng nhập]';
    if (/^(data|javascript|blob):/i.test(raw)) return '[Đã ẩn nội dung '+raw.split(':',1)[0]+']';
    return raw;
}
function supported(raw) {
    if(!/^https?:\/\/[^/?#]+/i.test(raw) || /[\x00-\x1f\x7f\\]/.test(raw) ||
        raw.split('/')[2].includes('@')) return false;
    try { const url=new URL(raw); return !!url.hostname && !url.username && !url.password; }
    catch { return false; }
}

// Advisory approximation only. WHATWG URL handling differs from Foundation.
// Never use this result to merge, transfer ownership or rewrite signed URLs.
function hint(raw) {
    const u=new URL(raw), host=u.hostname.toLowerCase(), path=u.pathname.toLowerCase();
    const params=[...u.searchParams], hasQ=params.some(([k])=>k.toLowerCase()==='q');
    if ((host.includes('google.')&&path==='/search'&&hasQ) || (host.includes('duckduckgo.com')&&hasQ)
        || (host.includes('yandex.')&&path.startsWith('/images/search')) ||
        (host.includes('bing.com')&&['/images/search','/search'].includes(path))) return raw;
    const query=params.filter(([name])=>{
        const k=name.toLowerCase();
        return !k.startsWith('utm_') && !['fbclid','gclid','igshid','mc_cid','mc_eid','msclkid','yclid'].includes(k)
            && !(k==='si' && (host.includes('youtube.com') || host==='youtu.be'));
    });
    return key(u.host.replace(/^www\./,''), path.replace(/\/+$/,''),query).toLowerCase();
}

// Weave sibling lists. When blocked, walk backwards to an actual cycle
// and drop its weakest edge. A node downstream of the cycle may be the
// first remaining item, yet its constraints can still be met.
function order(sequences, context, warnings, label) {
    const nodes=new Map();
    sequences.forEach(([,values],priority)=>{
        let prev;
        for(const id of new Set(values)) {
            if(!nodes.has(id)) nodes.set(id,{next:new Set(),before:new Map()});
            if(prev!==undefined && !nodes.get(prev).next.has(id)) {
                nodes.get(prev).next.add(id);
                nodes.get(id).before.set(prev,priority);
            }
            prev=id;
        }
    });
    const keys=[...nodes.keys()], ready=keys.filter(k=>!nodes.get(k).before.size);
    const position=new Map();
    let cursor=0, head=0;
    function release(from,to) {
        const incoming=nodes.get(to).before;
        incoming.delete(from);
        if(!incoming.size) ready.push(to);
    }
    while(position.size<nodes.size) {
        if(head===ready.length) {
            while(position.has(keys[cursor])) cursor++;
            const walk=new Map();
            let id=keys[cursor];
            while(!walk.has(id)) {
                const [from,priority]=nodes.get(id).before.entries().next().value;
                walk.set(id,{from,to:id,priority});
                id=from;
            }
            let cut=walk.get(id), edge=cut;
            do {
                if(edge.priority>cut.priority) cut=edge;
                edge=walk.get(edge.from);
            } while(edge.to!==id);
            nodes.get(cut.from).next.delete(cut.to);
            release(cut.from,cut.to);
            continue;
        }
        const id=ready[head++];
        position.set(id,position.size);
        for(const x of nodes.get(id).next) release(id,x);
    }
    for(const [version,values] of sequences) {
        let prev;
        for(const id of new Set(values)) {
            if(prev!==undefined && position.get(prev)>position.get(id))
                warnings.push({context,version,before:label(prev),after:label(id)});
            prev=id;
        }
    }
    return [...position.keys()];
}

function siblings(rows) {
    const groups=new Map();
    for (const row of rows) put(groups,row.parent,row);
    for (const [parent,items] of groups) {
        // nil ranks use the physical offset *within this sibling group*.
        groups.set(parent,items.map((item,i)=>({item,rank:item.rank??i}))
            .sort((a,b)=>a.rank-b.rank).map(x=>x.item));
    }
    return groups;
}

function merge(sources, {prefer=0,joinNames=false,keepPending=false,picks=new Map()}={}) {
    check(sources.length===3 && sources.every(Boolean),'Chọn đủ ba bản sao.');
    const inputs=versions.map((version,i)=>({...sources[i],version,i}))
        .sort((a,b)=>Number(b.i===prefer)-Number(a.i===prefer));
    const report={inputs:[],orderPriority:inputs.map(s=>s.version),joinNames,keepPending,
        excluded:[],pendingClosed:[],lostEdges:[],orderChanges:[],differentPaths:[],
        sameNames:[],similarURLs:[],choices:[],titles:[],tabs:[],bookmarks:[],folders:[]};
    const blocking=[], alerts=[];
    const state={tabs:[],checkedEntries:[],adBlockMode:'Vừa',bookmarks:[],bookmarkFolders:[],
        tagCatalog:[],tabMetadataVersion:1,visitedHashes:{}};

    function choose(type,subject,values,optional=false) {
        const candidates=[...values].map(([value,labels])=>({value,sources:[...new Set(labels)]}));
        if(candidates.length<2) return candidates[0]?.value;
        const id=key(type,subject), value=picks.get(id);
        const selected=values.has(value) ? value : optional ? candidates[0].value : undefined;
        const item={id,type,subject,candidates,selected};
        (optional ? report.titles : report.choices).push(item);
        if(selected===undefined) blocking.push(item);
        return selected;
    }
    function title(subject,rows) {
        const quality = t => !t.title.trim() || ['Đang tải…','Đang tải...','Trang chủ','QuickPiP',t.url].includes(t.title) ? 0 : 1;
        const values=new Map();
        for(const t of [...rows].sort((a,b)=>quality(b)-quality(a)))
            put(values,t.title,t.version);
        return choose('Tiêu đề',subject,values,true);
    }
    const tabs=new Map(), tabOrder=[], childURLs=new Set(), similar=new Map();
    const seenVersions=new Set();
    for(const s of inputs) {
        const {version,info}=s;
        const projected=project(s,keepPending);
        report.inputs.push({version,...info,afterPending:projected.length});
        if((info.packageVersion && info.packageVersion!==version) || (s.i===0 && info.schema!=null) ||
            (s.i===1 && info.schema===6))
            alerts.push(version+' nhận dữ liệu có phiên bản khác dự kiến. Kiểm tra lại ô nguồn.');
        if(seenVersions.has(info.digest)) alerts.push('Có hai bản sao chứa JSON giống hệt nhau.');
        seenVersions.add(info.digest);
        const byID=new Map(projected.map(t=>[t.id,t]));
        for(const t of s.pages) if(!byID.has(t.id)) report.pendingClosed.push({version,url:forReview(t.url)});
        const seq=[];
        for(const [index,t] of projected.entries()) {
            if(!supported(t.url)) {
                const home=t.url.trim().toLowerCase()==='minicc://home';
                report.excluded.push({version,kind:home?'Home':'Tab',url:forReview(t.url)});
                continue;
            }
            let parent=t.parent && byID.get(t.parent).url;
            if(parent!=null && (parent===t.url || !supported(parent))) {
                report.lostEdges.push({version,url:t.url,parent:forReview(parent),reason:'Mẹ trùng URL con hoặc bị loại'});
                parent=null;
            }
            if(parent) childURLs.add(parent);
            if(!tabs.has(t.url)) tabs.set(t.url,{id:newID(),url:t.url,rows:[],parents:new Map(),groups:new Map()});
            const node=tabs.get(t.url);
            if(parent) put(node.parents,parent,version);
            if(t.group?.trim()) put(node.groups,t.group,version);
            node.rows.push({...t,version,index,parent});
            seq.push(t.url);
        }
        tabOrder.push([version,seq]);
        s.foldersByParent=siblings(s.folders);
        s.linksByParent=siblings(s.links);
    }
    for(const t of tabs.values()) {
        put(similar,hint(t.url),t.url);
        if(t.parents.size && (t.parents.size>1 || childURLs.has(t.url))) {
            const choices=new Map(t.parents);
            choices.set(null,childURLs.has(t.url)?['Có tab con']:['Tách riêng']);
            t.parent=choose('Mẹ của tab',t.url,choices);
        } else t.parent=t.parents.keys().next().value ?? null;
        t.group=choose('Nhóm cũ',t.url,t.groups);
    }
    report.similarURLs=[...similar.values()].filter(g=>g.length>1);
    const urls=order(tabOrder,'Mảng tab',report.orderChanges,x=>x);
    for(const url of urls) {
        const t=tabs.get(url);
        let parent=t.parent;
        // A chosen mother must itself be a root. Never flatten to a
        // grandparent that no source actually linked to this tab.
        if(parent && tabs.get(parent).parent) {
            if(t.parents.size>1 || childURLs.has(url)) {
                blocking.push({type:'Mẹ đã thành con',subject:url});
            } else {
                report.lostEdges.push({url,parent,reason:'Mẹ được chọn làm con. Tab này sẽ tách riêng.'});
                parent=null;
            }
        }
        const matching=t.rows.filter(x=>x.parent===parent);
        const evidence=matching.length?matching:t.rows;
        // Preserve recency within the preferred source where the edge exists.
        const preferred=evidence.filter(x=>x.version===evidence[0].version).reduce((a,b)=>b.date<a.date?b:a);
        const item={id:t.id,urlString:url,title:title(url,t.rows),createdAt:preferred.date};
        if(parent) {
            item.groupRootID=tabs.get(parent).id;
            if(matching.some(x=>x.adopted)) item.wasAdopted=true;
        }
        if(t.group!=null) item.groupTag=t.group;
        state.tabs.push(item);
        report.tabs.push({id:t.id,url,title:item.title,parent,group:t.group,createdAt:item.createdAt,
            adopted:!!item.wasAdopted,sources:t.rows.map(x=>({version:x.version,position:x.index+1,createdAt:x.date,parent:x.parent,group:x.group}))});
    }
    state.activeTabID=state.tabs[0]?.id;
    // The visible tab order is date-based and can differ from array order.
    // Report inversions only between tabs that remain siblings.
    function display(rows,children) {
        const latest=new Map();
        for(const t of rows) if(t.parent)
            latest.set(t.parent,Math.max(latest.get(t.parent)??-Infinity,t.createdAt));
        for(const t of rows) put(children,t.parent??null,{url:t.url,time:Math.max(t.createdAt,latest.get(t.url)??-Infinity)});
        for(const group of children.values()) group.sort((a,b)=>b.time-a.time);
    }
    const finalGroups=new Map(),positions=new Map();
    display(report.tabs,finalGroups);
    for(const group of finalGroups.values()) group.forEach((t,i)=>positions.set(t.url,i));
    for(const {version} of inputs) {
        const rows=[], groups=new Map();
        for(const t of report.tabs) for(const src of t.sources) if(src.version===version)
            rows.push({...src,url:t.url});
        display(rows.sort((a,b)=>a.position-b.position),groups);
        for(const [parent,group] of groups) {
            let before;
            for(const after of new Set(group.map(t=>t.url))) {
                if(tabs.get(after).parent!==parent) continue;
                if(before && positions.get(before)>positions.get(after)) report.orderChanges.push({
                    context:parent?'Con của '+parent:'Các nhánh hiển thị',version,before,after});
                before=after;
            }
        }
    }
    const oldPaths=new Map(), home={id:null,path:[],sources:inputs.map(s=>({s,id:null}))};
    const queue=[home];
    for(let q=0;q<queue.length;q++) {
        const base=queue[q], folderSeq=[], linkSeq=[], children=new Map(), bookmarks=new Map();
        const path=base.path.join(' / ') || '(gốc)';
        const ambiguous=new Set();
        for(const {s,id} of base.sources) {
            const seen=new Set();
            for(const f of s.foldersByParent.get(id)||[]) {
                if(seen.has(f.name)) ambiguous.add(f.name);
                seen.add(f.name);
            }
        }
        const same=new Map();
        for(const {s,id} of base.sources) {
            const seq=[], links=[];
            for(const f of s.foldersByParent.get(id)||[]) {
                const k=joinNames && !ambiguous.has(f.name) ? key('name',f.name) : key('id',f.id,f.name);
                if(!children.has(k)) {
                    const child={id:newID(),path:[...base.path,f.name],name:f.name,sources:[]};
                    children.set(k,child);
                    put(same,f.name,child);
                }
                const child=children.get(k);
                child.sources.push({s,id:f.id});
                seq.push(k);
                put(oldPaths,f.id,{version:s.version,path:child.path});
            }
            for(const b of s.linksByParent.get(id)||[]) {
                if(!supported(b.url)) {
                    report.excluded.push({version:s.version,kind:'Dấu trang',url:forReview(b.url),path});
                    continue;
                }
                put(bookmarks,b.url,{...b,version:s.version});
                links.push(b.url);
            }
            folderSeq.push([s.version,seq]);
            linkSeq.push([s.version,links]);
        }
        for(const [name,entries] of same) if(entries.length>1)
            report.sameNames.push({path,name,copies:entries.length,ambiguous:ambiguous.has(name)});
        const folderOrder=order(folderSeq,'Thư mục '+path,report.orderChanges,k=>children.get(k).name);
        folderOrder.forEach((k,sortOrder)=>{
            const child=children.get(k);
            queue.push(child);
            const f={id:child.id,name:child.name,sortOrder};
            if(base.id) f.parentID=base.id;
            state.bookmarkFolders.push(f);
            report.folders.push({id:f.id,parent:base.id,path:child.path,sortOrder,
                sources:child.sources.map(x=>({version:x.s.version,id:x.id}))});
        });
        const linkOrder=order(linkSeq,'Dấu trang '+path,report.orderChanges,x=>x);
        linkOrder.forEach((url,sortOrder)=>{
            const rows=bookmarks.get(url);
            const item={id:newID(),title:title('Thư mục '+q+' · '+path+' · '+url,rows),urlString:url,sortOrder};
            if(base.id) item.folderID=base.id;
            state.bookmarks.push(item);
            report.bookmarks.push({parent:base.id,path:base.path,url,title:item.title,sortOrder,sources:rows.map(x=>x.version)});
        });
    }
    for(const paths of oldPaths.values()) if(new Set(paths.map(x=>key(x.path))).size>1) report.differentPaths.push(paths);
    if(report.excluded.some(x=>x.kind!=='Home')) alerts.push('Có URL không thể nhập. Xem các mục bị loại trước khi xác nhận.');
    if(report.lostEdges.length) alerts.push('Một số liên kết mẹ–con không thể giữ. Kiểm tra những tab phải tách.');
    if(report.orderChanges.length) alerts.push('Có thứ tự mâu thuẫn. Có thể đổi nguồn ưu tiên rồi so sánh.');
    if(report.differentPaths.length) alerts.push('Một số thư mục cùng UUID đã đổi vị trí hoặc tên. Giữ cả các đường dẫn.');
    if(inputs.some(s=>s.pending.length)) alerts.push(keepPending?'Đang giữ cả tab chờ đóng.':'Đã áp dụng lệnh đóng hợp lệ như khi mở lại MiniCC.');
    check(state.tabs.length,'Không có tab HTTP(S) hợp lệ để nhập.');
    check(state.tabs.length<=100000 && state.bookmarks.length+state.bookmarkFolders.length<=100000,
        'Vượt giới hạn CleanGraph 2.3.1.');
    report.summary={tabs:state.tabs.length,children:state.tabs.filter(t=>t.groupRootID).length,
        groups:new Set(state.tabs.map(t=>t.groupTag).filter(Boolean)).size,
        folders:state.bookmarkFolders.length,bookmarks:state.bookmarks.length,
        collapsedTabs:report.tabs.reduce((n,t)=>n+t.sources.length-1,0),
        collapsedLinks:report.bookmarks.reduce((n,t)=>n+t.sources.length-1,0)};
    report.alerts=alerts;
    report.unresolved=blocking.map(({type,subject})=>({type,subject}));
    return {state,report,blocking};
}

// Whitelist output fields at construction. No source metadata or media is
// copied into this one-member native backup. Verify the bytes we will save.
async function pack(result) {
    check(!result.blocking.length,'Còn xung đột chưa giải quyết.');
    const {state}=result;
    const data=encode(state);
    check(data.length<=stateLimit,'JSON đầu ra vượt 64 MiB.');
    const manifest=encode({version:1,browserSchema:1,mcvVersion:2,appVersion:'2.3.1',appBuild:'2030100',
        created:now(),snapshotID:newID(),scope,exclusions,inventory:[{bytes:data.length,sha256:await hash(data)}]});
    const size=new Uint8Array(8);
    new DataView(size.buffer).setBigUint64(0,BigInt(manifest.length));
    const blob=new Blob(['MINICCB1',data,manifest,await crypto.subtle.digest('SHA-256',manifest),size],
        {type:'application/octet-stream'});
    const parsed=await read(blob);
    check(parsed.info.digest===await hash(data) && parsed.info.skippedMembers===0,'Kiểm tra đầu ra thất bại.');
    return blob;
}
return {versions,read,merge,pack};
})();
if(typeof module!=='undefined') module.exports=CleanGraph;
