'use strict';
(() => {
  let groups=[],timer=null,refreshing=false,acting=false,confirming=false,initialized=false;
  const selected=new Set();
  const labels={core:'🔒 关键保护',creative:'创作 / 办公',safe_close:'可临时退出',other:'只读'};
  const lamps={healthy:'健康',warning:'留意占用',critical:'内存紧张'};
  function active() {return !closed && currentPage==='memory' && !document.hidden;}
  function sync() {
    const chosen=groups.filter(g => selected.has(g.groupId) && g.category==='safe_close');
    $('memCount').textContent='已选 '+chosen.length+' 个应用 · 当前工作集 '+fmt(chosen.reduce((n,g) => n+g.workingSetBytes,0));
    $('lighten').disabled=!chosen.length || acting || refreshing;
    $('recommend').disabled=acting || refreshing || !groups.some(g => g.category==='safe_close');
    $('refreshMemory').disabled=$('memClear').disabled=acting || refreshing;
    $('processes').inert=acting || refreshing;
  }
  function render(data) {
    const chosenNames=new Set(groups.filter(g => selected.has(g.groupId)).map(g => g.name));
    groups=data.groups;selected.clear();
    const stats=$('memStats'), memory=el('div',undefined,'panel drive '+data.status), head=el('div',undefined,'line');
    head.append(el('strong',data.usedPercent.toFixed(1)+'%'),el('span',lamps[data.status],'lamp'));
    memory.append(head,bar(data.usedPercent),el('p','已用 '+fmt(data.usedBytes)+' / 共 '+fmt(data.totalBytes)),el('b','可用 '+fmt(data.freeBytes)));
    const pages=el('div',undefined,'panel drive'), uptime=el('div',undefined,'panel drive');
    pages.append(el('p','分页文件 · 当前 / 已分配'),el('strong',num(data.pageFileCurrentMB)+' MB'),el('p','已分配 '+num(data.pageFileAllocMB)+' MB · 峰值 '+num(data.pageFilePeakMB)+' MB'));
    uptime.append(el('p','连续开机'),el('strong',data.uptimeText),el('p',data.uptimeTip || '按工作集汇总同名进程，实际可用内存会随时变化。'));
    stats.replaceChildren(memory,pages,uptime);
    const root=$('processes');root.replaceChildren();
    for (const g of groups) {
      const row=el('div',undefined,'item process '+g.category), body=el('div'), meta=el('div',undefined,'meta');
      const head=el('div',undefined,'rowhead'), title=el('strong',g.name,'label');
      head.append(title,el('strong',fmt(g.workingSetBytes),'size'));
      meta.append(el('span',labels[g.category],'badge'),el('span',g.procCount+' 个进程 · 私有内存 '+fmt(g.privateBytes)));
      body.append(head,meta,el('p',g.explanation));
      if (g.exePath || g.sampleTitle) {
        const d=el('details');d.append(el('summary','查看应用信息'),el('div',g.exePath,'path'),el('div',g.sampleTitle,'path'));body.append(d);
      }
      if (g.category==='safe_close') {
        const input=el('input');input.type='checkbox';input.value=g.groupId;input.setAttribute('aria-label',g.name);
        if (chosenNames.has(g.name)) {selected.add(g.groupId);input.checked=true;}
        input.onchange=() => {if (input.checked) selected.add(g.groupId);else selected.delete(g.groupId);sync();};
        row.append(input);
      } else row.append(el('span','—','subtle'));
      row.append(body);root.append(row);
    }
    $('memNote').textContent='上次刷新 '+new Date().toLocaleTimeString()+' · 仅允许勾选可临时退出的软件。';
  }
  async function refresh() {
    if (!active() || refreshing || acting || confirming) return;
    refreshing=true;sync();
    if (!initialized) $('memNote').textContent='正在读取内存与进程分组…';
    try {
      const data=await api('memory/status',undefined,'GET');
      if (!closed) {render(data);initialized=true;}
    } catch (error) {
      if (!closed) $('memNote').textContent=error.message;
    } finally { refreshing=false;if (!closed) sync(); }
  }
  function schedule() {
    clearInterval(timer);timer=null;
    if (active() && $('autoMemory').checked) timer=setInterval(refresh,5000);
  }
  function onPage() {schedule();if (active()) refresh();}
  document.addEventListener('pagechange',onPage);
  document.addEventListener('visibilitychange',onPage);
  $('autoMemory').onchange=schedule;
  $('refreshMemory').onclick=refresh;
  function choose(all) {
    selected.clear();
    for (const cb of $('processes').querySelectorAll('input')) {cb.checked=all;if (all) selected.add(cb.value);}
    sync();
  }
  $('recommend').onclick=() => choose(true);
  $('memClear').onclick=() => choose(false);
  $('lighten').onclick=() => {
    const chosen=groups.filter(g => selected.has(g.groupId) && g.category==='safe_close');
    if (!chosen.length || refreshing) return;
    const label=el('label',undefined,'check'), force=el('input');force.type='checkbox';
    label.append(force,'对无主窗口托盘进程允许强制结束');
    confirming=true;
    $('dialog').addEventListener('close',() => {confirming=false;},{once:true});
    ask('确认临时退出应用',[
      el('strong',chosen.map(g => g.name).join('、'),'label'),
      el('p','先请求正常退出，等待最多 3 秒。未完成的同步、下载与编辑可能中断，请先保存。'),
      label,el('p','默认不强制结束。强制结束可能导致数据丢失。','danger')
    ],async () => {
      acting=true;changing=true;sync();controls();
      try {
        const data=await api('memory/lighten',{groupIds:chosen.map(g => g.groupId),allowForce:force.checked});
        const panel=$('memResult');panel.hidden=false;
        panel.replaceChildren(el('h3','可用内存 '+fmt(data.before.freeBytes)+' → '+fmt(data.after.freeBytes)));
        for (const r of data.results) panel.append(el('p',r.name+' · 已退出 '+r.closedCount+' · 仍在运行 '+r.remainingCount+' · '+r.reason));
        selected.clear();
      } finally {
        acting=false;changing=false;confirming=false;controls();sync();await refresh();
      }
    },'确认轻量化');
  };
})();
