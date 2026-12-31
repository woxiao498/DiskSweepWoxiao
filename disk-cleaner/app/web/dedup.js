'use strict';
(() => {
  let groups=[], permanent=false;
  const selected=new Set();
  const groupRows=new Map();
  function syncGroup(g) {
    const remaining=g.files.filter(f => !selected.has(f.fileId)).length;
    for (const row of groupRows.get(g)) {
      row.input.checked=selected.has(row.file.fileId);
      const keep=remaining===1 && !row.input.checked;
      row.input.disabled=keep;
      row.badge.hidden=!keep;
    }
  }
  function updateTotal() {
    let bytes=0;
    for (const g of groups) for (const f of g.files) if (selected.has(f.fileId)) bytes+=g.sizeBytes;
    $('dupeCount').textContent='已选 '+num(selected.size)+' 份副本';
    $('dupeBytes').textContent=fmt(bytes)+(permanent?' · 不可恢复':' · 回收后暂不释放');
    syncScans();
  }
  function choose(sort) {
    selected.clear();
    for (const group of groups) {
      if (sort) {
        const keep=group.files.slice().sort(sort)[0];
        for (const f of group.files) if (f!==keep) selected.add(f.fileId);
      }
      syncGroup(group);
    }
    updateTotal();
  }
  function reset() {
    selected.clear();groupRows.clear();groups=[];
    $('dupeList').replaceChildren();$('dupeTools').hidden=true;
    permanent=false;$('dupeMode').setAttribute('aria-checked','false');
  }
  function show(s) {
    groups=s.groups;
    $('dupeProgress').textContent='完成 · 遍历 '+num(s.scannedFiles)+' 个文件 · 精核 '+num(s.hashedFiles)+' 份 · 跳过 '+num(s.skipped)+' 处';
    $('dupeSummary').textContent='发现 '+num(s.groupCount)+' 组重复文件 · 最多可省 '+(s.reclaimableBytes/GiB).toFixed(2)+' GB'+
      (s.groupCount>groups.length?'（展示前 '+groups.length+' 组）':'');
    $('dupeTools').hidden=false;
    const fragment=document.createDocumentFragment();
    for (const g of groups) {
      const card=el('article',undefined,'panel group review'), rows=[];
      const title=el('h3',g.files[0].name,'label');
      title.append(el('small','可省 '+fmt(g.reclaimableBytes)));
      card.append(title,el('div',g.files.length+' 份 · 每份 '+fmt(g.sizeBytes)+' · SHA-256  '+g.sha256Short,'fingerprint'));
      for (const file of g.files) {
        const row=el('div',undefined,'item'), input=el('input'), info=el('div');
        const label=el('label',file.path,'label'), actions=el('div',undefined,'meta');
        input.type='checkbox';input.id='copy-'+file.fileId;label.htmlFor=input.id;
        const badge=el('span','🔒 保留底本','badge');
        actions.append(el('span','修改时间 '+file.lastWrite.replace('T',' ')),badge,btn('打开位置',() => api('open-location',{fileId:file.fileId})));
        input.onchange=() => {
          if (!input.checked) selected.delete(file.fileId);
          else if (g.files.some(f => f!==file && !selected.has(f.fileId))) selected.add(file.fileId);
          syncGroup(g);updateTotal();
        };
        rows.push({input,file,badge});info.append(label,actions);row.append(input,info);card.append(row);
      }
      groupRows.set(g,rows);syncGroup(g);fragment.append(card);
    }
    $('dupeList').replaceChildren(fragment);updateTotal();
  }
  $('keepFirst').onclick=() => choose((a,b) => Date.parse(a.createdAt)-Date.parse(b.createdAt) || a.path.localeCompare(b.path));
  $('keepShort').onclick=() => choose((a,b) => a.path.length-b.path.length || a.path.localeCompare(b.path));
  $('dupeClear').onclick=() => choose(null);
  $('dupeMode').onclick=() => {
    permanent=!permanent;$('dupeMode').setAttribute('aria-checked',permanent);updateTotal();
  };
  const phases={collecting:'1/3 收集文件',quick_hash:'2/3 头尾速筛',full_hash:'3/3 SHA-256 精核',done:'正在汇总'};
  $('dupeScan').onclick=() => run(() => volumeScan('dupe','dedup',
    {drives:driveChoices('dupeDrives'),minSizeMB:Number($('minSize').value)},() => {
      reset();$('dupeReport').hidden=true;
    },s => phases[s.phase]+' · 已读 '+num(s.scannedFiles)+' · 同大小 '+num(s.candidateFiles)+' · 精核 '+num(s.hashedFiles), show));
  $('dupeClean').onclick=() => {
    if (!selected.size || groups.some(g => g.files.every(f => selected.has(f.fileId)))) return;
    const fileIds=[...selected], mode=permanent?'permanent':'recycle';
    const list=el('details');list.append(el('summary','逐项核对选中路径'));
    for (const g of groups) for (const f of g.files) if (selected.has(f.fileId)) list.append(el('div',f.path,'path'));
    ask('确认清理重复副本',[
      el('strong','每组均已自动保留至少 1 份底本'),
      el('div',fileIds.length+' 份 · '+$('dupeBytes').textContent,'dialogRow'),
      el('p',permanent?'将彻底删除选中副本，无法恢复。':'优先移入回收站，回收失败会跳过。',permanent?'danger':''),list
    ],async () => {
      changing=true;controls();$('dupeTools').inert=true;
      try {
        const data=await api('dedup/clean',{fileIds,mode});
        reset();showCleanReport(data,$('dupeReport'),'dupeScan');
        $('dupeProgress').textContent='清理已结束。再次查重可核对剩余副本。';
        $('dupeReport').scrollIntoView({block:'center'});
      } finally { changing=false;$('dupeTools').inert=false;controls(); }
    },permanent?'确认彻底删除':'确认移入回收站');
  };
})();
