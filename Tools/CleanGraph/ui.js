'use strict';
const $=id=>document.getElementById(id);
function element(tag,text,cls='') {
    const e=document.createElement(tag);
    e.className=cls;
    if(text!=null) e.textContent=text;
    return e;
}
const sources=[null,null,null], picks=new Map(), pageSize=50;
let result, section=0, page=0, rows=[], busy=false;
function resetReview() {
    picks.clear();
    rows=[];
    $('list').replaceChildren();
    $('nav').replaceChildren();
    result=null;
    $('review').hidden=$('final').hidden=true;
    $('search').value=$('error').textContent='';
    const n=sources.filter(Boolean).length;
    $('count').textContent=n+' / 3 nguồn';
    $('run').disabled=n!==3;
}
CleanGraph.versions.forEach((version,i)=>{
    const card=element('div',null,'input');
    const top=element('div',null,'cardtop');
    const status=element('div','','status');
    status.setAttribute('role','status');
    const input=element('input'),button=element('button','Chọn tệp');
    input.type='file';
    input.hidden=true;
    input.accept='.json,.miniccbackup,.bak';
    input.id='source'+i;
    button.setAttribute('aria-label','Chọn tệp '+version);
    button.onclick=()=>input.click();
    top.append(element('h3',version),element('div',null,'spacer'),element('span',i===0?'Gốc':i===1?'LAB':'Astra 2','tag'));
    card.append(top,element('p',i===0?'minibrowser_state.json':'.miniccbackup hoặc JSON'),status,input,button);
    $('inputs').append(card);
    input.onchange=async()=>{
        const file=input.files[0];
        if(!file) return;
        sources[i]=null;
        resetReview();
        card.className='input';
        status.className='status';
        status.textContent='Đang đọc…';
        button.disabled=true;
        try {
            const read=await CleanGraph.read(file);
            const d=read.info;
            sources[i]=read;
            status.replaceChildren(element('b',d.tabs+' tab · '+d.bookmarks+' dấu trang'),
                element('div',d.children+' tab con · '+d.folders+' thư mục','muted'),
                element('div',file.name+' · '+(d.packageVersion||'JSON')+' · '+(d.schema?'v'+d.schema:'đời cũ'),'muted'));
            card.className='input ready';
            button.textContent='Đổi tệp';
        } catch(e) {
            status.textContent=e.message;
            status.className='status error';
        } finally {
            button.disabled=false;
            input.value='';
            resetReview();
        }
    };
});
for(const name of ['joinNames','keepPending','prefer']) $(name).onchange=resetReview;
$('reset').onclick=()=>location.reload();
function render(initial=false) {
    try {
        result=CleanGraph.merge(sources,{prefer:Number($('prefer').value),joinNames:$('joinNames').checked,
            keepPending:$('keepPending').checked,picks});
    } catch(e) {
        resetReview();
        $('error').textContent=e.message;
        return;
    }
    const {report:r,state,blocking}=result, s=r.summary;
    $('review').hidden=$('final').hidden=false;
    $('metrics').replaceChildren();
    for(const [label,n] of [['Tab',s.tabs],['Tab con',s.children],['Nhóm cũ',s.groups],['Thư mục',s.folders],['Dấu trang',s.bookmarks]]) {
        const metric=element('div');
        metric.append(element('strong',n),element('span',label));
        $('metrics').append(metric);
    }
    $('dedup').textContent='Đã gộp '+s.collapsedTabs+' bản tab trùng và '+s.collapsedLinks+' dấu trang trùng trong cùng thư mục.';
    const warnings=[...r.alerts];
    if(r.titles.length) warnings.push('Có '+r.titles.length+' mục có nhiều tiêu đề. Xem mục Tiêu đề khác nếu muốn đổi.');
    if(blocking.length) warnings.unshift('Cần xử lý '+blocking.length+' lựa chọn trước khi xuất. Cấu trúc hiện tại là bản tạm.');
    if(s.groups) warnings.push('Tên nhóm cũ còn trong groupTag. Bộ lọc của 2.3.1 dùng tag nên có thể không hiện các nhóm này.');
    $('alerts').replaceChildren(...warnings.map(x=>element('div',x,'warn')));
    const tabs=new Map(r.tabs.map(t=>[t.url,{...t,children:[]}]));
    const roots=[];
    for(const t of tabs.values()) {
        if(t.parent && !tabs.get(t.parent)?.parent) tabs.get(t.parent).children.push(t);
        else roots.push(t);
    }
    for(const t of roots) {
        t.children.sort((a,b)=>b.createdAt-a.createdAt);
        t.latest=Math.max(t.createdAt,t.children[0]?.createdAt??t.createdAt);
    }
    const tree=[];
    for(const t of roots.sort((a,b)=>b.latest-a.latest)) {
        for(const row of [t,...t.children]) {
            const from=[...new Set(row.sources.map(x=>x.version))].join(', ');
            tree.push({label:row.title||row.url,detail:row.url,note:from+
                (row.parent?' · Mẹ '+row.parent:' · '+row.children.length+' con')+
                (row.group?' · '+row.group:''),child:!!row.parent});
        }
    }
    const folders=new Map(),links=new Map(),book=[];
    function add(map,id,value) {if(!map.has(id)) map.set(id,[]);map.get(id).push(value);}
    for(const f of state.bookmarkFolders) add(folders,f.parentID,f);
    for(const b of state.bookmarks) add(links,b.folderID,b);
    function branch(id,path) {
        for(const f of folders.get(id)||[]) {
            const full=[...path,f.name];
            book.push({label:'▸ '+full.join(' / '),note:'Thư mục · '+(f.sortOrder+1),child:path.length>0});
            branch(f.id,full);
        }
        for(const b of links.get(id)||[]) book.push({label:b.title||b.urlString,detail:b.urlString,
            note:(path.join(' / ')||'(gốc)')+' · '+(b.sortOrder+1),child:path.length>0});
    }
    branch(undefined,[]);
    const notes=[];
    for(const x of r.lostEdges) notes.push({label:x.reason,detail:x.url+'\n'+x.parent,note:x.version});
    for(const x of r.excluded) notes.push({label:'Loại · '+x.kind,detail:x.url,note:x.version});
    for(const x of r.pendingClosed) notes.push({label:'Chờ đóng',detail:x.url,note:x.version});
    for(const x of r.orderChanges) notes.push({label:'Đảo thứ tự · '+x.context,detail:x.before+'\n'+x.after,note:x.version});
    for(const x of r.sameNames) notes.push({label:'Thư mục trùng tên · '+x.copies+' bản',detail:x.path+' / '+x.name,
        note:x.ambiguous?'Có thư mục cùng tên trong một nguồn. Giữ tách biệt.':'Có thể chọn gộp theo đường dẫn.'});
    for(const x of r.differentPaths) notes.push({label:'Cùng ID, khác đường dẫn',detail:x.map(v=>v.version+' · '+v.path.join(' / ')).join('\n')});
    const options=x=>({label:x.type,detail:x.subject,choice:x});
    rows=[['Quyết định',r.choices.map(options)],['Tab',tree],['Dấu trang',book],
        ['Lưu ý',notes],['Tiêu đề khác',r.titles.map(options)],
        ['URL gần giống',r.similarURLs.map(group=>({label:'Giữ riêng · '+group.length+' URL',detail:group.join('\n')}))]];
    if(initial) {section=blocking.length?0:1;page=0;$('search').value='';}
    $('nav').replaceChildren(...rows.map(([name,items],i)=>{
        const btn=element('button',name+' ('+items.length+')');
        btn.onclick=()=>{section=i;page=0;$('search').value='';draw();};
        return btn;
    }));
    $('approve').checked=false;
    $('approve').disabled=blocking.length>0;
    $('blocked').textContent=blocking.length?'Chưa thể xuất. Mở mục Quyết định để xử lý các liên kết hoặc nhóm mâu thuẫn.':'';
    $('save').disabled=true;
    $('saved').textContent='';
    draw(!initial);
    if(initial) $('review').scrollIntoView({block:'start'});
}
function draw(stay=false) {
    Array.from($('nav').children).forEach((btn,i)=>btn.classList.toggle('chosen',section===i));
    const query=$('search').value.trim().toLowerCase();
    const items=rows[section][1].filter(x=>!query || [x.label,x.detail,x.note].join(' ').toLowerCase().includes(query));
    const list=$('list'),offset=stay?list.scrollTop:0;
    list.replaceChildren();
    const pages=Math.max(1,Math.ceil(items.length/pageSize));
    page=Math.min(page,pages-1);
    $('page').textContent=(page+1)+' / '+pages;
    $('prev').disabled=page===0;
    $('next').disabled=page+1===pages;
    $('total').textContent=items.length+' mục';
    for(const row of items.slice(page*pageSize,(page+1)*pageSize)) {
        const node=element('div',null,row.child?'item child':'item');
        node.append(element('b',row.label));
        if(row.detail) node.append(element('div',row.detail,'url'));
        if(row.note) node.append(element('small',row.note));
        if(row.choice) {
            const x=row.choice, menu=element('select');
            menu.setAttribute('aria-label',x.type+' '+x.subject);
            menu.append(new Option('Chọn phương án…',''));
            x.candidates.forEach((c,i)=>{
                const opt=new Option((c.value===null?'Giữ ở gốc':c.value||'(trống)')+' · '+c.sources.join(', '),String(i));
                menu.append(opt);
                if(c.value===x.selected) menu.value=String(i);
            });
            menu.onchange=()=>{
                if(menu.value==='') picks.delete(x.id);
                else picks.set(x.id,x.candidates[Number(menu.value)].value);
                render();
            };
            node.append(menu);
            const invalid=x.type==='Mẹ của tab' && result.blocking.some(b=>b.subject===x.subject && b.type==='Mẹ đã thành con');
            if(invalid) node.append(element('div','Mẹ đã thành con ở nhánh khác. Chọn mẹ khác hoặc giữ ở gốc.','error'));
            if(x.selected!=null) node.append(element('div',x.selected,'url'));
        }
        list.append(node);
    }
    if(!items.length) list.append(element('p','Không có mục nào.'));
    list.scrollTop=offset;
}
$('search').oninput=()=>{page=0;draw();};
$('prev').onclick=()=>{page--;draw();};
$('next').onclick=()=>{page++;draw();};
$('run').onclick=()=>render(true);
$('approve').onchange=()=>{$('save').disabled=busy || !$('approve').checked || result.blocking.length>0;};
function download(blob,ext) {
    const a=element('a');
    a.href=URL.createObjectURL(blob);
    a.download='MiniCC-Clean-'+new Date().toISOString().replace(/[:.]/g,'-')+ext;
    a.click();
    setTimeout(()=>URL.revokeObjectURL(a.href),60000);
    return a.download;
}
$('report').onclick=()=>download(new Blob([JSON.stringify(result.report,null,2)],{type:'application/json'}),'.json');
$('save').onclick=async()=>{
    const selected=result;
    if(busy || !selected || selected.blocking.length || !$('approve').checked) return;
    busy=true;
    $('save').disabled=true;
    try {
        const blob=await CleanGraph.pack(selected);
        if(selected===result && $('approve').checked) {
            $('saved').textContent='Đã kiểm tra tệp. Xem mục Tải xuống của trình duyệt để nhận '+download(blob,'.miniccbackup');
        }
    } catch(e) { $('saved').textContent=e.message; }
    finally {
        busy=false;
        if(result) $('approve').onchange();
    }
};
resetReview();
