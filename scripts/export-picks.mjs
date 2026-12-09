import {shotLabel,shotPicture} from './shot-pick.mjs';
import {publicationLink,campaignDestination} from './publication-link.mjs';
const root=new URL('./',import.meta.url);
const css=`*{box-sizing:border-box}html{background:#f5f3ed;color:#192820;font:16px/1.55 system-ui,sans-serif}body{max-width:980px;margin:auto;padding:24px clamp(16px,4vw,48px)}header{border-bottom:2px solid;padding-bottom:8px;font:italic 900 38px Arial}h1,h2,p{margin:.45em 0}h2{font-family:"Yu Mincho",serif}article{padding:22px 0;border-top:1px solid #afb9ad;break-inside:avoid}figure{margin:.6em 0}img{display:block;max-width:100%;height:auto}figcaption,footer{font-size:13px;color:#455447}blockquote{border-left:3px solid #275e50;margin:10px 0;padding-left:14px;overflow-wrap:anywhere}aside{display:flex;flex-wrap:wrap;gap:12px}aside figure{flex:1 1 180px;max-width:48%}a{color:#215346}nav{display:flex;gap:18px;flex-wrap:wrap;margin:15px 0}@media print{nav{display:none}article{page-break-inside:avoid}}`;

async function imageAt(path){
 const img=new Image();img.src=new URL(path,root);await img.decode();return img;
}
const angleStyle=`
.focus-pair{display:grid;grid-template-columns:minmax(0,2fr) minmax(0,1fr);gap:12px;align-items:center}
.focus-pair img{width:100%}
@media(max-width:560px){.focus-pair{grid-template-columns:1fr;gap:0}.focus-pair figure:last-child{max-width:320px}}
.wipe{position:relative}.wipe img{width:100%}.wipe img+img{position:absolute;inset:0;clip-path:inset(0 calc(100% - var(--edge)) 0 0)}
.wipe:after{content:"";position:absolute;left:var(--edge);inset-block:0;border-left:1px solid white;pointer-events:none}
.boundary{display:flex;align-items:center;gap:10px;font-size:14px}.boundary input{flex:1;min-width:0;accent-color:#204a3e}
@media print{.boundary{display:none}}
.angles{border:0;padding:0;margin:12px 0;min-width:0}
.angles legend{font-weight:650;margin-bottom:6px}
.options{display:grid;grid-template-columns:repeat(var(--count),minmax(0,1fr));gap:4px}
.options>input{position:absolute;clip-path:inset(50%);width:1px;height:1px}
.options>label{grid-row:1;text-align:center;cursor:pointer;padding:9px 2px;border:1px solid #98a398;border-radius:3px;font-variant-numeric:tabular-nums}
.options input:checked+label{background:#204a3e;color:white}
.options input:focus-visible+label{outline:3px solid #b95220;outline-offset:1px}
.options figure{display:none;grid-column:1/-1;grid-row:2}
.options input:checked+label+figure{display:block}
@media print{.options label,.angles legend{display:none}}
`;
export async function exportPicks(items,titles){
 let publication;
 try{
  const response=await fetch(new URL('publication.json',root),{cache:'no-store',signal:AbortSignal.timeout(2000)});
  if(response.ok){const config=await response.json();if(config?.version===1)publication=config}
 }catch{/* The collection can also be exported without an organizer. */}
 const doc=document.implementation.createHTMLDocument('RANGLE | 視点リスト');
 function append(parent,tag,text){
  const node=doc.createElement(tag);if(text!==undefined)node.textContent=text;parent.append(node);return node;
 }
 function photo(parent,image,caption,paint){
  const fig=append(parent,'figure'),c=document.createElement('canvas');
  c.width=image.naturalWidth||image.width;c.height=image.naturalHeight||image.height;
  const ctx=c.getContext('2d');ctx.drawImage(image,0,0);if(paint)paint(ctx,c);
  const img=append(fig,'img');img.src=c.toDataURL('image/webp',.93);img.alt=caption;
  img.width=c.width;img.height=c.height;append(fig,'figcaption',caption);
 }
 function markRegion(ctx,x,y,w,h){
  // Scale the two-tone outline with the embedded overview.
  const unit=ctx.canvas.width/320;
  for(const [color,width] of [['#17221e',2],['#fff2a9',1]]){
   ctx.strokeStyle=color;ctx.lineWidth=width*unit;ctx.strokeRect(x,y,w,h);
  }
 }
 const angleAssets=new Map(),sharedRules=append(doc.head,'style');
 async function setAngleImage(img,path){
  const known=angleAssets.get(path);
  if(known){
   if(!known.className){
    known.className='shared-angle-'+known.index;
    sharedRules.append(doc.createTextNode('.'+known.className+'{content:url("'+known.first.src+'")}'));
    known.first.removeAttribute('src');known.first.className=known.className;
   }
   img.className=known.className;
   return;
  }
  const response=await fetch(new URL(path,root));if(!response.ok)throw Error('view unavailable');
  const blob=await response.blob();
  img.src=await new Promise((resolve,reject)=>{
   const reader=new FileReader();reader.onload=()=>resolve(reader.result);reader.onerror=reject;reader.readAsDataURL(blob);
  });
  angleAssets.set(path,{first:img,index:angleAssets.size});
 }
 async function brushSequence(parent,title,folder,frame,overview=false){
  const fig=append(parent,'figure');fig.dataset.brushSequence=title;
  const stack=append(fig,'div');stack.className=overview?'brushFrames brushOverview':'brushFrames';
  for(let n=0;n<12;n++){
   const still=append(stack,'img');still.dataset.frame=n;still.hidden=n!==frame;
   still.alt=title+' · '+(n+1)+'コマ目';await setAngleImage(still,folder+'/'+n+'.webp');
  }
  append(fig,'figcaption',title+' · '+(frame+1)+'コマ目');
 }
 async function angleChoices(parent,scene,selected,path,caption,comparison,reference=selected){
  const angles=[...new Set([-12,0,selected,reference,12])].sort((a,b)=>a-b);
  const field=append(parent,'fieldset');field.className='angles';
  append(field,'legend','視点を選ぶ');
  const options=append(field,'div');options.className='options';
  options.style.setProperty('--count',angles.length+(comparison?1:0));
  function choice(key,label,initial){
   const radio=append(options,'input');radio.type='radio';radio.name='angle-'+scene;
   radio.id=radio.name+'-'+key;radio.defaultChecked=initial;
   append(options,'label',label).htmlFor=radio.id;
  }
  if(comparison){
   choice('compare','比較',true);comparison(options);
   const fig=options.lastElementChild;fig.dataset.fixedAngle=reference;fig.dataset.viewAngle=selected;
  }
  for(const angle of angles){
   choice(String(angle),angle+'°',!comparison&&angle===selected);
   const fig=append(options,'figure'),img=append(fig,'img');
   img.dataset.angle=angle;await setAngleImage(img,path(angle));img.alt=caption+' · '+angle+'°';append(fig,'figcaption',img.alt);
  }
  return field;
 }
 doc.documentElement.lang='ja';
 const charset=doc.createElement('meta');charset.setAttribute('charset','utf-8');doc.head.prepend(charset);
 const meta=append(doc.head,'meta');meta.name='viewport';meta.content='width=device-width, initial-scale=1';
 append(doc.head,'style',css+angleStyle);append(doc.body,'header','RANGLE');append(doc.body,'h1','選んだ視点');
 const nav=append(doc.body,'nav');nav.setAttribute('aria-label','場面を選ぶ');
 for(const [i,item] of items.entries()){
  const [work,half,frame,x,y,,note,ref,split]=item,a=half/2;
  const article=append(doc.body,'article');article.id='scene-'+(i+1);
  const name=titles[work],link=append(nav,'a',(i+1)+' · '+name);link.href='#'+article.id;
  append(article,'h2',name);if(note)append(article,'blockquote',note);
  if(work==='pass'){
   const filename=h=>String(h+24).padStart(2,'0')+'.webp';
   const fixed=item.length===9?await imageAt('pass/hold/'+filename(ref)):null;
   const view=fixed?await imageAt('pass/hold/'+filename(half)):null;
   const comparison=fixed?parent=>photo(parent,view,'左 '+ref/2+'° ／ 右 '+a+'° · 境界 '+split+'%',(ctx,c)=>{
    const edge=c.width*split/100;ctx.save();ctx.beginPath();ctx.rect(0,0,edge,c.height);ctx.clip();ctx.drawImage(fixed,0,0);ctx.restore();
    if(split>0&&split<100){ctx.fillStyle='white';ctx.fillRect(edge-1,0,2,c.height)}
   }):null;
   await angleChoices(article,i,a,angle=>'pass/hold/'+filename(angle*2),'1.32秒',comparison,comparison?ref/2:a);
   if(comparison)article.querySelector('[data-fixed-angle]').dataset.split=split;
   if(x!==null){
    const detail=await imageAt('pass/detail/'+filename(half));
    const pair=append(article,'div');pair.className='focus-pair';
    const overview=document.createElement('canvas');overview.width=640;overview.height=360;
    const ctx=overview.getContext('2d');ctx.drawImage(detail,0,0,640,360);
    markRegion(ctx,(x-160)/3,(y-90)/3,320/3,60);
    const mapFig=append(pair,'figure'),map=append(mapFig,'img');
    map.src=overview.toDataURL('image/webp',.92);map.alt='コート全景と拡大範囲';
    append(mapFig,'figcaption','コート上の位置 · '+a+'°');
    const fig=append(pair,'figure');
    const c=document.createElement('canvas');c.width=320;c.height=180;
    c.getContext('2d').drawImage(detail,x-160,y-90,320,180,0,0,320,180);
    const img=append(fig,'img');img.src=c.toDataURL('image/webp',.95);img.alt='選んだ範囲の拡大 · '+a+'°';append(fig,'figcaption',img.alt);
   }
  }else if(work==='shot'){
   photo(article,await shotPicture(half,frame),shotLabel(half,frame));
   const fig=article.lastElementChild;fig.dataset.shotFrame=frame;fig.dataset.shotView=half;fig.dataset.savedLabel=shotLabel(half,frame);
   if(!doc.getElementById('shot-media-'+frame)){
    const response=await fetch(new URL('shot-lite/time-'+frame+'.mp4',root));
    if(!response.ok)throw Error('Missing shot angles');
    const blob=await response.blob();
    const encoded=await new Promise((resolve,reject)=>{
     const reader=new FileReader();reader.onload=()=>resolve(reader.result);reader.onerror=reject;reader.readAsDataURL(blob);
    });
    const asset=append(doc.body,'script',encoded);asset.type='application/octet-stream';asset.id='shot-media-'+frame;
   }
  }else{
   await brushSequence(article,'筆先の再構成範囲','motion/brush',frame,true);
   const strip=append(article,'aside');
   const choices=await angleChoices(article,i,a,angle=>'brush-stills/'+angle+'/'+frame+'.webp','筆先の再構成 · '+(frame+1)+'コマ目');
   choices.dataset.brushFrame=frame;
   for(const figure of choices.querySelectorAll('figure')){
    const first=figure.querySelector('img'),view=first.dataset.angle;
    first.dataset.frame=frame;figure.dataset.view=view;
    for(let n=0;n<12;n++){
     if(n===frame)continue;
     const still=append(figure,'img');still.hidden=true;still.dataset.frame=n;
     still.alt='筆先 · '+(n+1)+'コマ目 · '+view+'°';
     await setAngleImage(still,'brush-stills/'+view+'/'+n+'.webp');
    }
   }
   if(ref==='cameras')for(const id of [21,25])await brushSequence(strip,'撮影カメラ '+id,'camera-views/'+id,frame);
  }
  const footer=append(article,'footer',work==='shot'?'VRU Basketball Guangzhou · AVS-VRU / Jiahao Wu et al. · ':work==='pass'?'VRU Basketball Long360 · AVS-VRU / Jiahao Wu, Jie Liang et al. · ':'PaintUnicorn · Eva Dubar, Daniele Bonatto, Sarah Dury, Gauthier Lafruit · ');
  append(footer,'a','素材').href=work!=='brush'?'https://huggingface.co/datasets/BestWJH/VRU_Basketball':'https://zenodo.org/records/16317040';
  footer.append(' · ');append(footer,'a','CC BY 4.0').href='https://creativecommons.org/licenses/by/4.0/';footer.append(' · RANGLEによる視点再構成・編集');
  const entry=publicationLink(publication?.works?.[work]);
  const destination=campaignDestination(entry,work,publication?.campaign);
  if(entry&&destination){
   const url=new URL(destination);
   if(publication.campaign?.trim())url.searchParams.set('utm_medium','offline_collection');
   const info=append(article,'p',entry.organizer+' · ');
   append(info,'a',entry.label).href=url.href;
  }
 }
 if(doc.querySelector('[data-brush-frame]')){
  append(doc.head,'style',`[data-brush-frame] img[hidden],.brushFrames img[hidden]{display:none}
   .brushFrames{position:relative;width:fit-content;max-width:100%}
   .brushOverview:after{content:"";position:absolute;left:34.375%;top:50%;width:31.25%;height:37.5%;border:2px solid #fff2a9;outline:1px solid #17221e;pointer-events:none}`);
  append(doc.body,'script',`for(const field of document.querySelectorAll('[data-brush-frame]')){
   const label=document.createElement('label'),range=document.createElement('input'),count=document.createElement('output');
   label.className='boundary';range.type='range';range.min='1';range.max='12';range.value=Number(field.dataset.brushFrame)+1;
   range.setAttribute('aria-label','筆先のコマ');label.append('筆先のコマ',range,count);field.append(label);
   const figures=field.closest('article').querySelectorAll('[data-brush-sequence],figure[data-view]');
   function show(){
    const frame=Number(range.value)-1;count.value=range.value+' / 12';range.setAttribute('aria-valuetext',range.value+'コマ目');
    for(const fig of figures){
     for(const img of fig.querySelectorAll('img'))img.hidden=Number(img.dataset.frame)!==frame;
     fig.querySelector('figcaption').textContent=fig.dataset.brushSequence?fig.dataset.brushSequence+' · '+range.value+'コマ目':'筆先 · '+range.value+'コマ目 · '+fig.dataset.view+'°';
    }
   }
   range.oninput=show;show();
  }`);
 }
 if(doc.querySelector('[data-shot-frame]')){
  append(doc.head,'style','.shotViewer{width:100%;height:auto;display:block}.shotViewer[hidden],figure[data-shot-frame] img[hidden]{display:none}@media print{.shotViewer{display:none}figure[data-shot-frame] img[hidden]{display:block}figure[data-shot-frame] figcaption{display:none}figure[data-shot-frame]:after{content:attr(data-saved-label)}}');
  append(doc.body,'script',`for(const fig of document.querySelectorAll('[data-shot-frame]')){
   const image=fig.querySelector('img'),caption=fig.querySelector('figcaption'),initial=Number(fig.dataset.shotView);
   const video=document.createElement('video'),label=document.createElement('label'),range=document.createElement('input');
   video.className='shotViewer';video.hidden=true;video.muted=true;video.playsInline=true;
   label.className='boundary';range.type='range';range.min=0;range.max=40;range.value=initial;
   range.setAttribute('aria-label','シュートの視点');label.append('CAM 20',range,'CAM 30');
   fig.insertBefore(video,caption);fig.append(label);
   function paint(){
    const v=Number(range.value),saved=v===initial;
    range.setAttribute('aria-valuetext','視点 '+v);
    if(!saved&&!video.hasAttribute('src'))video.src=document.getElementById('shot-media-'+fig.dataset.shotFrame).textContent;
    if(!saved){
     if(video.readyState<2||video.seeking)return;
     if(Math.floor(video.currentTime*25)!==v){video.currentTime=(v+.25)/25;return}
    }
    image.hidden=!saved;video.hidden=saved;
    caption.textContent=(Number(fig.dataset.shotFrame)/25).toFixed(2)+'秒 · 視点 '+v;
   }
   video.onloadeddata=video.onseeked=paint;
   video.onerror=()=>{range.value=initial;range.disabled=true;paint();caption.append(' · 映像を再生できないため保存視点を表示しています。')};
   range.oninput=paint;paint();
  }`);
 }
 if(doc.querySelector('[data-fixed-angle]')){
  // Leave the saved split image in place in viewers that disable scripts.
  append(doc.body,'script',`for(const fig of document.querySelectorAll('[data-fixed-angle]')){
   const options=fig.parentElement,find=angle=>options.querySelector('img[data-angle="'+angle+'"]');
   const wipe=document.createElement('div');wipe.className='wipe';
   wipe.append(find(fig.dataset.viewAngle).cloneNode(),find(fig.dataset.fixedAngle).cloneNode());
   const label=document.createElement('label'),slider=document.createElement('input');
   label.className='boundary';slider.type='range';slider.min=0;slider.max=100;slider.value=fig.dataset.split;
   label.append('比較する境界',slider);
   function update(){
    wipe.style.setProperty('--edge',slider.value+'%');
    fig.querySelector('figcaption').textContent='左 '+fig.dataset.fixedAngle+'° ／ 右 '+fig.dataset.viewAngle+'° · 境界 '+slider.value+'%';
    slider.setAttribute('aria-valuetext',slider.value+'%');
   }
   fig.firstElementChild.replaceWith(wipe);fig.append(label);
   slider.addEventListener('input',update);update();
  }`);
 }
 const url=URL.createObjectURL(new Blob(['<!doctype html>',doc.documentElement.outerHTML],{type:'text/html;charset=utf-8'}));
 const link=document.createElement('a');link.href=url;link.download='RANGLE-視点集-'+items.length+'場面.html';link.click();
 setTimeout(()=>URL.revokeObjectURL(url),60000);
}
