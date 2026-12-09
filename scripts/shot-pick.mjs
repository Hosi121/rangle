export function shotLabel(view,frame){
 return (frame/25).toFixed(2)+'秒 · 視点 '+view;
}
export async function shotPicture(view,frame,recorded=true){
 if(recorded&&(view===0||view===40)){
  const image=new Image();image.src=new URL('shot-originals/'+(view===0?'20':'30')+'-'+frame+'.webp',import.meta.url);
  await image.decode();return image;
 }
 const path=frame===205?'shot-orbit-820.mp4':'shot-orbits/'+frame+'.mp4';
 const response=await fetch(new URL(path,import.meta.url));if(!response.ok)throw Error('Missing orbit');
 const src=URL.createObjectURL(await response.blob()),video=document.createElement('video');
 try{
  video.muted=true;video.playsInline=true;
  await new Promise((resolve,reject)=>{video.onloadeddata=resolve;video.onerror=reject;video.src=src});
  await new Promise((resolve,reject)=>{video.onseeked=resolve;video.onerror=reject;video.currentTime=(view+.25)/25});
  const c=document.createElement('canvas');c.width=video.videoWidth;c.height=video.videoHeight;
  c.getContext('2d').drawImage(video,0,0);return c;
 }finally{video.removeAttribute('src');video.load();URL.revokeObjectURL(src)}
}

export function comparisonFile(leftImage,rightImage,{frame,left,right,split,width,height},sponsor=null){
 const offer=document.createElement('aside');
 if(sponsor){
  const name=document.createElement('small'),link=document.createElement('a');
  name.textContent=sponsor.organizer;link.textContent=sponsor.label+' ↗';
  link.href=sponsor.url;link.rel='noopener noreferrer';link.target='_blank';offer.append(name,link);
 }
 const markup=`<!doctype html><html lang="ja"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>広州のシュート · 2視点比較 | RANGLE</title>
<style>*{box-sizing:border-box}body{margin:0 auto;max-width:1100px;padding:16px;background:#111513;color:#f1f3ec;font:16px/1.5 system-ui,sans-serif}header{border-bottom:1px solid #49524b;padding-bottom:10px;color:#d9fb75;font:italic 900 28px Arial}h1{font-size:clamp(20px,4vw,36px);margin:14px 0}figure{position:relative;width:min(100%,calc(70vh * ${width}/${height}));margin:0 auto;touch-action:pan-y;cursor:ew-resize}img{display:block;width:100%}img+img{position:absolute;inset:0;clip-path:inset(0 calc(100% - var(--edge)) 0 0)}figure:after{content:"";position:absolute;inset-block:0;left:var(--edge);border-left:1px solid white;pointer-events:none}label{display:flex;align-items:center;gap:12px;margin:15px 0}input{min-width:0;flex:1;accent-color:#d9fb75}small,a{color:#bec7bc}output{font-variant-numeric:tabular-nums}aside{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;border-block:1px solid #49524b;padding:14px 0;margin-top:14px}aside a{color:#d9fb75;font-weight:650;text-underline-offset:4px}</style>
<header>RANGLE</header><h1>広州のシュート · ${(frame/25).toFixed(2)}秒</h1>
<figure style="--edge:${split}%"><img src="${rightImage}" alt="右の視点 ${right}"><img src="${leftImage}" alt="左の視点 ${left}"></figure>
<label>左 · 視点 ${left}<input aria-label="二つの視点の境界" type="range" min="0" max="100" value="${split}">右 · 視点 ${right}</label>
<output>境界 ${split}%</output>${sponsor?offer.outerHTML:''}<p><small>VRU Basketball Guangzhou · AVS-VRU / Jiahao Wu et al. · <a href="https://creativecommons.org/licenses/by/4.0/">CC BY 4.0</a> · RANGLE 再構成・編集</small></p>
<script>
const image=document.querySelector('figure'),slider=document.querySelector('input'),value=document.querySelector('output');
function update(){image.style.setProperty('--edge',slider.value+'%');value.value='境界 '+slider.value+'%';slider.setAttribute('aria-valuetext',slider.value+'%')}
slider.oninput=update;update();
function move(e){const rect=image.getBoundingClientRect();slider.value=Math.round(100*(e.clientX-rect.left)/rect.width);update()}
image.onpointerdown=e=>{if(e.isPrimary&&e.button===0){image.setPointerCapture(e.pointerId);move(e)}};
image.onpointermove=e=>{if(image.hasPointerCapture(e.pointerId))move(e)};
</script></html>`;
 return new Blob([markup],{type:'text/html;charset=utf-8'});
}
