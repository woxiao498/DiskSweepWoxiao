'use strict';
(() => {
  const canvas = $('spaceTree'), ctx = canvas.getContext('2d');
  const kinds = {dir:'目录',video:'视频',audio:'音频',image:'图片',archive:'压缩包',app:'程序',doc:'文档',other:'其他'};
  const light = ['#d2ddd7','#ff8854','#d5bfdf','#92c8b1','#e9c277','#9bbcd1','#d9db87','#cdc8bf'];
  const dark = ['#31484a','#9d482b','#694d79','#246651','#805b26','#365c79','#62662c','#464853'];
  let layer = null, rects = [], hover = null, revision = 0;

  // Squarified layout: keep adding to the row while its worst aspect ratio improves.
  function worst(row,side) {
    if (!row.length) return Infinity;
    const sum = row.reduce((n,r) => n + r.area,0);
    return Math.max(side*side*row[0].area/(sum*sum),sum*sum/(side*side*row[row.length-1].area));
  }
  function squarify(children,w,h) {
    const total = sum(children);
    if (!total || !w || !h) return [];
    const queue = children.filter(c => c.sizeBytes > 0).sort((a,b) => b.sizeBytes-a.sizeBytes)
      .map(item => ({item,area:item.sizeBytes*w*h/total}));
    const output = [];
    let x = 0, y = 0;
    while (queue.length && w>0 && h>0) {
      const row = [], side = Math.min(w,h), vertical = w >= h;
      while (queue.length && worst(row.concat(queue[0]),side) <= worst(row,side)) row.push(queue.shift());
      const thickness = row.reduce((n,r) => n+r.area,0)/side;
      let pos = 0;
      for (const cell of row) {
        const length = cell.area/thickness;
        output.push({item:cell.item,x:x+(vertical?0:pos),y:y+(vertical?pos:0),
          w:vertical?thickness:length,h:vertical?length:thickness});
        pos += length;
      }
      if (vertical) { x+=thickness; w-=thickness; } else { y+=thickness; h-=thickness; }
    }
    return output;
  }
  function paint() {
    if (!layer || $('map').hidden) return;
    const w=canvas.clientWidth,h=canvas.clientHeight,scale=window.devicePixelRatio || 1;
    if (!w || !h) return;
    if (canvas.width !== Math.round(w*scale) || canvas.height !== Math.round(h*scale)) {
      canvas.width=Math.round(w*scale); canvas.height=Math.round(h*scale);
    }
    ctx.setTransform(scale,0,0,scale,0,0);
    ctx.clearRect(0,0,w,h);
    const night=document.documentElement.classList.contains('dark'), palette=night?dark:light;
    rects=squarify(layer.children,w,h);
    rects.forEach(({item,x,y,w,h},i) => {
      const pad=Math.min(1,w/6,h/6);
      ctx.fillStyle=item.isDir && i%3 ? (night?['','#3e5453','#40515d']:['','#bbcec6','#c2d1da'])[i%3] : palette[Object.keys(kinds).indexOf(item.category)];
      ctx.fillRect(x+pad,y+pad,w-2*pad,h-2*pad);
      if (item===hover) {
        ctx.strokeStyle=night?'#fffdf9':'#141414';ctx.lineWidth=3;
        if (w>6 && h>6) ctx.strokeRect(x+2,y+2,w-4,h-4);
      }
      if (w<50 || h<28) return;
      ctx.save();ctx.beginPath();ctx.rect(x+3,y+3,w-6,h-6);ctx.clip();
      ctx.fillStyle=night?'#fffdf9':'#141414';
      ctx.font='600 '+(w>215 && h>105?18:13)+'px "Segoe UI","Microsoft YaHei",sans-serif';
      let title=item.name;
      if (ctx.measureText(title).width>w-18) {
        let chars=Array.from(title);
        while (chars.length && ctx.measureText(chars.join('')+'…').width>w-18) chars.pop();
        title=chars.join('')+'…';
      }
      ctx.fillText(title,x+9,y+20);
      ctx.font='bold 13px Consolas,monospace';
      const bytes=fmt(item.sizeBytes);
      if (h>=49 && ctx.measureText(bytes).width<=w-18) ctx.fillText(bytes,x+9,y+40);
      if (item.isDir && h>78 && w>75) ctx.fillText('↘',x+w-22,y+h-12);
      ctx.restore();
    });
  }
  function key() {
    const palette=document.documentElement.classList.contains('dark')?dark:light;
    $('legend').replaceChildren(...Object.values(kinds).map((name,i) => {
      const label=el('span',name);label.style.setProperty('--key',palette[i]);return label;
    }));
  }
  function describe(item) {
    if (!layer) return;
    const a=item || layer.node, pct=layer.node.sizeBytes ? a.sizeBytes/layer.node.sizeBytes*100 : 0;
    $('mapDetail').replaceChildren(el('strong',a.name+' · '+num(a.sizeBytes)+' B · '+pct.toFixed(2)+'% · '+num(a.fileCount)+' 个文件'),
      el('div',a.path || '其余小项合并展示，仅供查看。'));
  }
  function hit(event) {
    const bounds=canvas.getBoundingClientRect(), x=event.clientX-bounds.left, y=event.clientY-bounds.top;
    const r=rects.find(b => x>=b.x && x<b.x+b.w && y>=b.y && y<b.y+b.h);
    return r && r.item;
  }
  const openNode = nodeId => api('open-location',{nodeId});
  async function enter(nodeId) {
    const ticket=++revision;
    const data=await api('treemap/node?nodeId='+encodeURIComponent(nodeId),undefined,'GET');
    if (ticket!==revision) return;
    layer=data;hover=null;
    const crumbs=data.breadcrumbs;
    $('crumbs').replaceChildren(...crumbs.map(c => btn(c.name,() => enter(c.nodeId))));
    $('parent').disabled=crumbs.length<2;
    $('parent').onclick=() => run(() => enter(crumbs[crumbs.length-2].nodeId));
    $('mapOpen').disabled=false;
    $('mapOpen').onclick=() => run(() => openNode(nodeId));
    $('mapEmpty').hidden=!!data.node.sizeBytes;
    $('mapEmpty').textContent='此目录没有可显示的非空文件。';
    $('bigFiles').replaceChildren();
    for (const [index,file] of data.topFiles.entries()) {
      const r=el('div',undefined,'rankRow'), actions=el('div',undefined,'line');
      actions.append(el('strong',fmt(file.sizeBytes),'size'),btn('打开位置',() => api('open-location',{viewId:file.viewId})));
      r.append(el('strong',String(index+1).padStart(2,'0')+'  '+file.name,'label'),
        bar(data.node.sizeBytes?file.sizeBytes/data.node.sizeBytes*100:0),actions,el('div',file.path,'path'));
      $('bigFiles').append(r);
    }
    if (!data.topFiles.length) $('bigFiles').append(el('p','没有可显示的文件。'));
    paint();describe();
  }
  canvas.onmousemove=e => {
    const item=hit(e);
    if (hover===item) return;
    hover=item;canvas.style.cursor=item && item.nodeId?'pointer':'default';paint();describe(item);
  };
  canvas.onmouseleave=() => {hover=null;paint();describe();};
  canvas.onclick=e => {
    const a=hit(e);
    if (a && a.nodeId) run(() => a.isDir?enter(a.nodeId):openNode(a.nodeId));
  };
  canvas.oncontextmenu=e => {
    e.preventDefault();
    const a=hit(e);
    if (a && a.nodeId) run(() => openNode(a.nodeId));
  };
  $('mapScan').onclick=() => run(() => volumeScan('map','treemap',{drive:driveChoices('mapDrives')[0]},() => {
    layer=null;hover=null;rects=[];revision++;
    canvas.width=canvas.width;
    $('crumbs').replaceChildren();$('bigFiles').replaceChildren();
    $('mapOpen').disabled=$('parent').disabled=true;
    $('mapEmpty').hidden=false;$('mapEmpty').textContent='正在计算各目录占用…';
    $('mapDetail').textContent='悬停看详情 · 单击目录下钻 · 右键打开位置';
  },s => '已读 '+num(s.fileCount)+' 个文件 · '+num(s.dirCount)+' 个目录 · '+fmt(s.totalBytes),
  async s => {
    $('mapProgress').textContent='完成 · '+num(s.fileCount)+' 个文件 · '+fmt(s.totalBytes)+' · 跳过 '+num(s.skipped)+' 处 · '+(s.elapsedMs/1000).toFixed(2)+' 秒';
    await enter(s.rootId);
  }).finally(() => {if (!layer && !closed) $('mapEmpty').textContent='选择磁盘，重新生成空间地图。';}));
  new ResizeObserver(paint).observe(canvas);
  new MutationObserver(() => { key();paint(); }).observe(document.documentElement,{attributes:true,attributeFilter:['class']});
  document.addEventListener('pagechange',() => {if (!closed) paint();});
  key();
})();
