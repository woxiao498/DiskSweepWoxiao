'use strict';
const token = new URLSearchParams(window.location.hash.slice(1)).get('token') || sessionStorage.getItem('session');
history.replaceState(null, "", "/");
if (token) sessionStorage.setItem('session', token);
const $ = id => document.getElementById(id);
const MiB = 1024 ** 2, GiB = 1024 ** 3;
const fmt = n => n >= GiB ? (n / GiB).toFixed(2) + ' GB' : n >= MiB ? (n / MiB).toFixed(2) + ' MB' :
  n >= 1024 ? (n / 1024).toFixed(1) + ' KB' : n + ' B';
const sum = list => list.reduce((a, b) => a + b.sizeBytes, 0);
const num = n => n.toLocaleString('zh-CN');
const selected = new Set(), letters = new Set(), admin = new Map();
let items = [], busy = false, permanent = false, closed = false, bootBusy = false, loaded = false;
let beatTimer, dialogAction, scanningDeep = false;

function el(tag, text, cls) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (cls) node.className = cls;
  return node;
}
function btn(text, action, cls = 'small') {
  const b = el('button', text, cls);
  b.onclick = () => run(action);
  return b;
}
function bar(percent) {
  const track = el('div', undefined, 'track'), fill = el('i');
  fill.style.width = Math.max(0, Math.min(100, percent)) + '%';
  track.append(fill);
  return track;
}
function note(message = '') {
  $('notice').hidden = !message;
  $('notice').textContent = message;
}
async function run(action) {
  try { note(); await action(); }
  catch (error) { note(error.message); $('notice').scrollIntoView({block:'nearest'}); }
}
async function api(path, body = {}, method = 'POST') {
  let response;
  try {
    response = await fetch('/api/' + path, {
      method, cache:'no-store', headers:{'X-Session-Token':token, 'Content-Type':'application/json'},
      body: method === 'POST' ? JSON.stringify(body) : undefined
    });
  } catch (_) { throw Error('本地服务已断开。请重新双击启动文件打开工具。'); }
  if (response.status === 403) throw Error('会话已失效，请从启动文件重新进入。');
  const data = await response.json();
  if (!response.ok || data.error) throw Error(data.error || '操作未完成，请重新体检。');
  return data;
}
function ask(title, nodes, action, caption = '确认') {
  $('dialogTitle').textContent = title;
  $('dialogBody').replaceChildren(...nodes);
  $('confirm').textContent = action ? caption : '知道了';
  $('cancel').hidden = !action;
  dialogAction = action;
  $('dialog').showModal();
}
$('cancel').onclick = () => $('dialog').close();
$('confirm').onclick = () => {
  $('dialog').close();
  if (dialogAction) run(dialogAction);
};
$('theme').onclick = () => localStorage.setItem('dark', document.documentElement.classList.toggle('dark'));
document.documentElement.classList.toggle('dark', localStorage.getItem('dark') === 'true');
$('safety').onclick = () => ask('清理前，请看这里', [
  el('p','扫描和操作仅在本机进行。清理日志与自启备份可能含个人路径，请勿随工具分享。'),
  el('p','放心清默认勾选。黄色项请核对，红色项只建议熟悉项目的人选择。活跃目录会锁定，临时文件逐个跳过。'),
  el('p','可撤回项交给 Windows 回收站，右键文件可还原。超出系统回收站限制时请取消删除。移入后通常不会立即增加可用空间。'),
  el('p','直清、清空回收站或选择彻底删除均不可撤回。清理前请展开佐证，先备份重要文件。','danger')
]);
$('quit').onclick = () => run(async () => {
  if (closed) return;
  await api('shutdown');
  closed = true;
  document.dispatchEvent(new Event('pagechange'));
  clearInterval(beatTimer);
  sessionStorage.removeItem('session');
  document.body.replaceChildren(el('main','卧笑盘清已退出，可以关闭此页面。','wrap panel'));
});
function renderDrives(drives) {
  volumeButtons(drives);
  $('drives').replaceChildren();
  $('selectors').replaceChildren();
  for (const d of drives) {
    const card = el('div',undefined,'panel drive ' + d.status), title = el('div',undefined,'line');
    title.append(el('strong',d.drive + ':'),el('span',({healthy:'健康',warning:'预警',critical:'空间紧张'})[d.status],'lamp'));
    const stats = el('div',undefined,'line'), free = el('span','剩余 ');
    free.append(el('span',(d.freeBytes / GiB).toFixed(2) + ' GB','capacity'));
    stats.append(free,el('span','空闲 ' + d.freePercent.toFixed(1) + '%'));
    const track = bar(100 - d.freePercent);
    track.title = '已用 ' + fmt(d.usedBytes) + ' / 共 ' + fmt(d.totalBytes);
    card.append(title,track,stats);
    $('drives').append(card);
    const label = el('label'), input = el('input');
    input.type = 'checkbox';
    input.checked = letters.has(d.drive);
    input.onchange = () => {
      if (input.checked) letters.add(d.drive); else letters.delete(d.drive);
      controls();
    };
    label.append(input,d.drive + ':');
    $('selectors').append(label);
  }
}
function controls() {
  const list = items.filter(i => selected.has(i.id));
  const direct = list.filter(i => permanent || i.forceDirect);
  const bytes = sum(list);
  $('count').textContent = list.length;
  $('amount').textContent = bytes && bytes < 10 * MiB ? fmt(bytes).split(' ')[0] : (bytes/GiB).toFixed(2);
  $('unit').textContent = bytes && bytes < 10 * MiB ? fmt(bytes).split(' ')[1] : 'GB';
  $('impact').textContent = '可撤回 ' + (list.length-direct.length) + ' 项 · ' + fmt(bytes - sum(direct)) +
    '　 /　直清 ' + direct.length + ' 项 · ' + fmt(sum(direct)) + '　 ' +
    (permanent || direct.length === list.length ? '本次已选项将直接彻底清理并立即释放空间（不可恢复）。' : '移入回收站的部分暂不释放空间。');
  $('clean').disabled = !list.length || busy;
  $('deep').disabled = !letters.size || busy;
  $('rescan').disabled = $('mode').disabled = $('defaults').disabled = $('clear').disabled = busy;
  $('quit').disabled = (busy && !scanningDeep) || bootBusy;
  syncScans();
  for (const cb of document.querySelectorAll('#selectors input')) cb.disabled = busy;
  for (const cb of document.querySelectorAll('#items input')) cb.disabled = busy || cb.dataset.locked === 'true';
}
function renderItems() {
  const root = $('items');
  root.replaceChildren();
  if (!items.length) root.append(el('div','本次没有发现符合条件的清理项。','panel'));
  for (const [risk,title] of [['safe','放心清'],['review','核对后删'],['advanced','进阶清理']]) {
    const list = items.filter(i => i.risk === risk).sort((a,b) => b.sizeBytes-a.sizeBytes);
    if (!list.length) continue;
    const group = el('section',undefined,'group panel ' + risk), h = el('h3',title + ' · ' + list.length);
    h.append(el('small',fmt(sum(list))));
    group.append(h);
    for (const i of list) {
      const row = el('article',undefined,'item' + (i.activeLocked ? ' locked' : ''));
      const cb = el('input'), label = el('label',i.title,'label'), body = el('div');
      cb.type = 'checkbox'; cb.id = 'i' + i.id; label.htmlFor = cb.id;
      cb.dataset.locked = i.activeLocked;
      cb.checked = selected.has(i.id);
      cb.onchange = () => { if (cb.checked) selected.add(i.id); else selected.delete(i.id); controls(); };
      const head = el('div',undefined,'rowhead'), meta = el('div',undefined,'meta');
      head.append(label,el('span',fmt(i.sizeBytes),'size'));
      const direct = permanent || i.forceDirect;
      meta.append(el('span',i.activeLocked ? '活跃锁定' : direct ? '直清' : '可撤回','badge' + (direct && !i.activeLocked ? ' direct':'')),
        el('span',i.drive + ' 盘 · ' + num(i.fileCount) + ' 个文件'));
      if (i.stage === 'deep') meta.append(el('span','深扫发现','badge'));
      if (i.activeLocked) meta.append(el('span',i.activeReason));
      const details = el('details'), evidence = el('div',undefined,'detail');
      evidence.append(el('div',i.plainDesc),el('div',i.path,'path'),el('p','最近写入　' + i.lastWrite.replace('T',' ')));
      for (const proof of i.evidence || []) evidence.append(el('div',proof,'path'));
      evidence.append(btn('打开位置',() => api('open-location',{itemId:i.id})));
      details.append(el('summary',i.category === 'recycle_bin' ? '查看原路径与大小' : '查看佐证与位置'),evidence);
      body.append(head,meta,el('p',i.consequence,i.category === 'installer' ? 'danger' : ''),details);
      row.append(cb,body);group.append(row);
    }
    root.append(group);
  }
  controls();
}
function defaults() {
  selected.clear();
  for (const i of items) if (i.defaultChecked && !i.activeLocked) selected.add(i.id);
  renderItems();
}
$('defaults').onclick = defaults;
$('clear').onclick = () => { selected.clear(); renderItems(); };
$('mode').onclick = () => {
  permanent = !permanent;
  $('mode').setAttribute('aria-checked',permanent);
  renderItems();
};
async function quick() {
  busy = true; controls();
  $('scanState').textContent = '闪电体检中…';
  const loading = el('div',undefined,'panel loading');
  loading.append(el('strong','正在检查临时文件和应用缓存…'),bar(36));
  $('items').replaceChildren(loading);
  try {
    const data = await api('scan/quick');
    items = data.items;
    renderDrives(data.drives);
    $('scanState').textContent = '闪电体检完成 · ' + (data.elapsedMs/1000).toFixed(2) + ' 秒';
    $('progress').hidden = true;
    $('rank').replaceChildren(el('p','深扫后显示前两层大目录。仅供查看，不会加入清理清单。'));
    defaults();
  } catch (e) {
    $('scanState').textContent = '体检未完成';
    items = []; selected.clear(); $('items').replaceChildren(btn('重新尝试',quick)); throw e;
  } finally { busy = false; controls(); }
}
$('rescan').onclick = () => run(quick);
$('deep').onclick = () => run(async () => {
  busy = scanningDeep = true; controls();
  $('progress').hidden = false;
  $('files').textContent = '正在准备…'; $('current').textContent = '';
  $('progress').querySelector('.track').hidden = false;
  try {
    await api('scan/deep',{drives:[...letters]});
    items = items.filter(i => i.stage === 'quick');
    for (const id of selected) if (!items.some(i => i.id === id)) selected.delete(id);
    renderItems(); $('rank').replaceChildren();
    while (!closed) {
      const s = await api('scan/deep/status',undefined,'GET');
      $('files').textContent = '已扫描 ' + num(s.fileCount) + ' 个文件';
      $('current').textContent = s.currentDir;
      if (s.done) {
        if (s.error) throw Error(s.error);
        $('current').textContent = '完成 · 新发现 ' + s.items.length + ' 项 · 跳过 ' + s.skipped + ' 个链接或不可读位置';
        items.push(...s.items); renderItems();
        $('rank').append(el('p','仅供查看，父目录已包含下级目录体积。'));
        for (const t of s.topDirs) {
          const r = el('div',undefined,'rankRow');
          const open = btn(t.path + ' ↗',() => api('open-location',{viewId:t.viewId}));
          open.title = '打开位置';
          r.append(open,bar(t.sizeBytes / s.topDirs[0].sizeBytes * 100),el('strong',fmt(t.sizeBytes),'size'));
          $('rank').append(r);
        }
        break;
      }
      if (s.state === 'idle') throw Error('扫描已重置，请重新开始。');
      await new Promise(resolve => setTimeout(resolve,650));
    }
  } catch (error) {
    if (!closed) {
      $('files').textContent = '深扫未完成';
      $('current').textContent = error.message;
    }
    throw error;
  } finally {
    busy = scanningDeep = false;
    if (!closed) { $('progress').querySelector('.track').hidden = true;controls(); }
  }
});
function breakdown(title,list,danger) {
  const box = el('div',undefined,'dialogRow' + (danger ? ' danger' : ''));
  box.append(el('span',title),el('span',list.length + ' 项 · ' + fmt(sum(list))));
  return box;
}
$('clean').onclick = () => {
  const list = items.filter(i => selected.has(i.id));
  const direct = list.filter(i => permanent || i.forceDirect);
  const rest = list.filter(i => !permanent && !i.forceDirect);
  const details = el('details');
  details.append(el('summary','逐项核对路径与操作'));
  for (const i of list) details.append(el('p',(direct.includes(i) ? '直清　' : '回收　') + i.path,'path'));
  ask('再次确认清理范围',[
    breakdown('将移入回收站（可恢复）',rest,false),
    breakdown('将直接彻底清理（不可恢复）',direct,true),
    el('p',direct.some(i => i.category === 'recycle_bin') ? '包含清空回收站，请先核对其中的文件。' : '占用、活跃或发生改变的项目可能会被跳过。'), details
  ],async () => {
    busy = true; controls(); $('clean').textContent = '正在清理…';
    try {
      const data = await api('clean',{itemIds:list.map(i => i.id),mode:permanent ? 'permanent':'recycle'});
      showCleanReport(data,$('report'),'rescan');
      items = items.filter(i => !selected.has(i.id)); selected.clear(); renderItems();
      $('report').scrollIntoView({block:'center'});
    } finally {
      busy = false; $('clean').replaceChildren('开始清理 ',el('span','↗')); controls();
    }
  },'确认清理');
};

function showCleanReport(data,panel,retry) {
  const stats = el('div',undefined,'grid'), title = el('div',undefined,'line');
  const files = data.results.reduce((a,r) => a+r.deleted,0), skipped = data.results.reduce((a,r) => a+r.skipped,0);
  title.append(el('h2','已处理 ' + num(files) + ' 个文件 · 跳过 ' + num(skipped)),btn('查看本次日志',() => api('open-document',{id:data.logId})));
  for (const after of data.after) {
    const before = data.before.find(d => d.drive === after.drive);
    if (!before) continue;
    const delta = after.freeBytes-before.freeBytes;
    const div = el('div');
    div.append(el('strong',after.drive + ' 盘可用空间 ' + (delta<0 ? '−':'＋') + fmt(Math.abs(delta))),
      el('p',fmt(before.freeBytes) + ' → ' + fmt(after.freeBytes)));
    stats.append(div);
  }
  panel.replaceChildren(title,stats,el('p','可用空间还会受其他程序写入影响。再次扫描可查看剩余项目。'));
  const incomplete = data.results.filter(r => r.reason || r.skipped > 0 || r.deleted === 0);
  if (incomplete.length) {
    const details = el('details');
    details.open = true;
    details.append(el('summary','跳过或未完成 · ' + incomplete.length + ' 项','danger'));
    for (const r of incomplete) {
      const row = el('div',undefined,'detail');
      row.append(el('strong',r.deleted === 0 ? '未清理/已跳过' : '部分未清理'),
        el('div',r.path,'path'),el('p',r.reason || '未返回具体原因，请查看本次日志。'));
      details.append(row);
    }
    details.append(el('p','请重新扫描核对剩余项目。'),btn(retry === 'rescan' ? '重新体检' : '重新查重',() => $(retry).click()));
    panel.append(details);
  }
  panel.hidden = false; renderDrives(data.after);
}

function bootControls(active) {
  bootBusy = active;
  $('refreshBoot').disabled = active;
  $('restore').disabled = active || !$('restore').dataset.ready;
  $('export').disabled = active || !admin.size;
  $('quit').disabled = changing || active || (busy && !scanningDeep);
  $('bootList').inert = active;
}
async function startup(message = '') {
  bootControls(true);
  $('bootNote').textContent = '正在检查启动文件夹、计划任务和服务…';
  try {
    const data = await api('startup/list',undefined,'GET');
    admin.clear(); loaded = true;
    $('bootNote').textContent = [message,...data.warnings].filter(Boolean).join(' · ');
    $('restore').dataset.ready = data.canRestore ? 'yes':'';
    $('bootStats').replaceChildren(); $('bootList').replaceChildren();
    for (const [key,name,tint] of [['zombie','已卸载僵尸项','advanced'],['optional','可优化项','review'],['protected','已保护关键项','safe']]) {
      const list = data.items.filter(i => i.group === key);
      const stat = el('div',name,'panel stat ' + tint);
      stat.append(el('strong',list.length)); $('bootStats').append(stat);
      const group = el('section',undefined,'panel group ' + tint);
      group.append(el('h3',name + ' · ' + list.length));
      if (!list.length) group.append(el('p','本次未发现对应项目。','item'));
      for (const i of list) {
        const locked = key === 'protected';
        const row = el('article',undefined,'item' + (locked ? ' locked':''));
        const body = el('div'), detail = el('details'), actions = el('div',undefined,'actions');
        const source = ({run:'注册表',service:'服务',folder:'启动文件夹',task:'计划任务',approval:'启动许可'})[i.source];
        detail.append(el('summary','查看来源与命令'),el('div',i.detail,'path'),el('div',i.command,'path'));
        body.append(el('strong',i.name,'label'),el('div',source + (i.userLevel ? ' · 用户':' · 系统只读') + (i.enabled ? ' · 已启用':' · 已禁用'),'meta'),el('p',i.explanation),detail);
        if (locked) actions.append(el('span','已保护','badge'));
        else if (i.userLevel) {
          const zombie = key === 'zombie' && i.source === 'run';
          const caption = zombie ? '删除僵尸项' : i.enabled ? '禁用':'启用';
          actions.append(btn(caption,() => ask(caption,[el('strong',i.name,'label'),el('p',i.explanation),el('p','调整前会自动备份。')],async () => {
            bootControls(true);
            try {
              await api('startup/toggle',{startupId:i.startupId,enabled:!zombie && !i.enabled});
              await startup('已更新，部分改动在下次登录后生效。');
            } finally { bootControls(false); }
          })));
        } else if (i.enabled) {
          const label = el('label','加入导出 ','actions'), cb = el('input');
          cb.type = 'checkbox';
          cb.onchange = () => {
            if (cb.checked) admin.set(i.startupId,i); else admin.delete(i.startupId);
            $('export').disabled = !admin.size;
          };
          label.append(cb);actions.append(label);
        }
        row.append(body,actions);group.append(row);
      }
      $('bootList').append(group);
    }
  } catch (e) { $('bootNote').textContent = '检查失败，请重试。'; throw e; }
  finally { bootControls(false); }
}
$('refreshBoot').onclick = () => run(startup);
$('restore').onclick = () => ask('还原用户启动项',[el('p','恢复本工具改过的用户自启、启动快捷方式和计划任务，不处理系统脚本。')],async () => {
  bootControls(true);
  try {
    const data = await api('startup/restore-all');
    await startup('已还原 ' + data.restored + ' 项，跳过 ' + data.skipped + ' 项。');
  } finally { bootControls(false); }
});
$('export').onclick = () => run(async () => {
  const body = {serviceNames:[],hklmNames:[],adminTaskNames:[]};
  for (const i of admin.values()) {
    body[i.source === 'service' ? 'serviceNames': i.source === 'task' ? 'adminTaskNames':'hklmNames'].push(i.name);
  }
  bootControls(true);
  try {
    const data = await api('startup/export-admin-scripts',body);
    $('exported').replaceChildren(el('p','已导出，尚未运行。' + data.path),btn('打开脚本目录',() => api('open-document',{id:data.id})));
  } finally { bootControls(false); }
});
let currentPage = 'disk', accelPage = 'memory';
function tab(page) {
  note();
  currentPage = page;
  const accel = page === 'memory' || page === 'boot';
  if (accel) accelPage = page;
  for (const key of ['disk','map','duplicates','memory','boot']) $(key).hidden = key !== page;
  $('accelNav').hidden = !accel;
  for (const [key,id] of Object.entries({disk:'diskTab',map:'mapTab',duplicates:'dupeTab',memory:'memoryTab',boot:'bootTab'}))
    $(id).setAttribute('aria-pressed',key === page);
  $('accelTab').setAttribute('aria-pressed',accel);
  document.dispatchEvent(new Event('pagechange'));
  if (page === 'boot' && !loaded && !bootBusy) run(startup);
}
$('diskTab').onclick = () => tab('disk');
$('mapTab').onclick = () => tab('map');
$('dupeTab').onclick = () => tab('duplicates');
$('accelTab').onclick = () => tab(accelPage);
$('memoryTab').onclick = () => tab('memory');
$('bootTab').onclick = () => tab('boot');

function driveChoices(id) {
  return [...$(id).querySelectorAll('input:checked')].map(e => e.value);
}
function volumeButtons(drives) {
  for (const id of ['mapDrives','dupeDrives']) {
    const selectedDrives = driveChoices(id), root = $(id);
    root.replaceChildren();
    for (const d of drives) {
      const label = el('label'), input = el('input');
      input.type = id === 'mapDrives' ? 'radio' : 'checkbox';
      input.name = id;
      input.value = d.drive;
      input.checked = selectedDrives.includes(d.drive) || (input.type === 'radio' && !selectedDrives.length && d === drives[0]);
      input.onchange = syncScans;
      label.append(input,d.drive + ':');
      root.append(label);
    }
  }
  syncScans();
}
let volumeJob = '', changing = false;
function syncScans() {
  for (const key of ['map','dupe']) {
    const locked = !!volumeJob || changing || busy;
    $(key+'Scan').disabled = locked || !driveChoices(key+'Drives').length;
    $(key+'Cancel').hidden = volumeJob !== key;
    for (const cb of $(key+'Drives').querySelectorAll('input')) cb.disabled = locked;
  }
  $('minSize').disabled = !!volumeJob || changing || busy;
  if (volumeJob || changing) $('deep').disabled = $('clean').disabled = true;
  $('dupeClean').disabled = !!volumeJob || changing || busy || !$('dupeList').querySelector('input:checked');
  if (changing) $('quit').disabled = true;
}
async function volumeScan(key,route,body,onStart,progress,finish) {
  if (volumeJob || busy || changing) return;
  volumeJob = key;
  const panel = $(key+'Progress'), cancel = $(key+'Cancel');
  cancel.disabled = true; syncScans();
  panel.textContent = '正在准备…';
  try {
    await api(route+'/scan',body);
    onStart();
    cancel.disabled = false;
    cancel.onclick = () => run(async () => {
      cancel.disabled = true;
      await api(route+'/cancel');
    });
    const loader = bar(36);
    loader.classList.add('running');
    const summary = el('strong'), currentPath = el('div',undefined,'path');
    panel.replaceChildren(loader,summary,currentPath);
    while (!closed) {
      const s = await api(route+'/status',undefined,'GET');
      if (s.state === 'canceled') { panel.textContent = '扫描已取消，可以重新开始。'; return; }
      if (s.done) { await finish(s);return; }
      if (s.state === 'idle') throw Error('扫描已重置，请重试。');
      summary.textContent = progress(s);
      currentPath.textContent = s.currentDir || s.currentPath || '';
      await new Promise(resolve => setTimeout(resolve,400));
    }
  } catch (error) {
    panel.textContent = error.message;
    throw error;
  } finally {
    volumeJob = '';
    if (!closed) controls();
  }
}
if (token) {
  const beat = () => api('heartbeat').catch(e => { if (!closed) note(e.message); });
  beat();
  beatTimer = setInterval(beat,5000);
  run(quick);
} else {
  controls();
  note('缺少本机会话，请从「点我启动-卧笑盘清」重新打开。');
}
