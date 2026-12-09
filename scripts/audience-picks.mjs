import {shotLabel} from './shot-pick.mjs';
const root=new URL('./',import.meta.url);
const personalKey='rangle:picks:'+root.pathname;
const visitorSlot=personalKey+':visitor';
const currentURL=new URL(location.href);
const startingVisit=self===top && currentURL.searchParams.get('visit')==='new';
let visitor=null;
try{
 if(startingVisit){
  sessionStorage.setItem(visitorSlot,crypto.randomUUID());
  currentURL.searchParams.delete('visit');
  history.replaceState(history.state,'',currentURL);
 }
 visitor=sessionStorage.getItem(visitorSlot);
}catch{
 if(startingVisit)visitor='unavailable';
}
// Match the numeric instance format already accepted by the local collector.
const visitWords=visitor?.replaceAll('-','').match(/^[a-f0-9]{32}$/i);
export const exhibitInstance=visitWords?visitWords[0].match(/.{8}/g).map(word=>parseInt(word,16)).join('-'):null;
const key=visitor?visitorSlot+':'+visitor:personalKey;
const pickStorage=()=>visitor?sessionStorage:localStorage;
addEventListener('pageshow',event=>{
 if(event.persisted){
  try{if(sessionStorage.getItem(visitorSlot)!==visitor)location.reload()}catch{}
 }
});
const titles={shot:'広州のシュート',pass:'パスの一瞬',brush:'筆先をまわり込む'};
const integer=(n,min,max)=>Number.isInteger(n)&&n>=min&&n<=max;
function valid(p){
 if(!Array.isArray(p)||p.length<7||p.length>9)return false;
 const [work,a,f,x,y,follow,note,ref,split]=p;
 if(work==='shot')return p.length===7&&integer(a,0,40)&&integer(f,178,213)&&x===null&&y===null&&follow===false&&typeof note==='string'&&note.length<=36;
 return (work==='pass'||work==='brush')&&integer(a,-24,24)&&integer(f,0,work==='pass'?0:11)
  &&(work==='pass'||a%2===0)&&((x===null&&y===null)||(work==='pass'&&integer(x,160,1760)&&integer(y,90,990)))
  &&typeof follow==='boolean'&&typeof note==='string'&&note.length<=36
  &&(p.length===7||(p.length===8&&work==='brush'&&ref==='cameras')||(p.length===9&&work==='pass'&&integer(ref,-24,24)&&integer(split,0,100)));
}
export function parsePicks(raw){
 if(!raw||raw.length>8000)throw Error();
 const rows=JSON.parse(raw);
 if(!Array.isArray(rows)||rows.length>8||!rows.every(valid))throw Error();
 return rows;
}
function receivedPicks(hash){
 const params=new URLSearchParams(hash.slice(1));
 if(!params.has('p'))return parsePicks(params.get('list'));
 const compact=params.get('p');
 if(!compact||compact.length>8000||!/^[A-Za-z0-9_-]+$/.test(compact))throw Error();
 const bytes=Uint8Array.from(atob(compact.replaceAll('-','+').replaceAll('_','/')),c=>c.charCodeAt(0));
 return parsePicks(new TextDecoder('utf-8',{fatal:true}).decode(bytes));
}
function local(){return parsePicks(pickStorage().getItem(key)||'[]')}
const feedListLink=document.querySelector('.mast a[href="picks.html"]');
function sceneThumbnail(p){
   const thumb=document.createElement('span'),image=new Image();
   thumb.className='pickThumb';image.alt='';image.loading='lazy';
   if(p[0]==='shot'){
    thumb.style.backgroundImage='url("'+new URL('shot-previews/'+p[2]+'.webp',root).href+'")';
    thumb.style.backgroundSize='700% 600%';
    thumb.style.backgroundPosition=(p[1]%7/6*100)+'% '+(Math.floor(p[1]/7)/5*100)+'%';
    return thumb;
   }
   image.src=new URL(p[0]==='pass'?'feed-preview/view-'+p[1]/2+'.webp':'covers/'+p[1]/2+'/'+p[2]+'.webp',root);
   thumb.append(image);
   if(p.length===9){
    const fixed=new Image();fixed.alt='';fixed.loading='lazy';fixed.src=new URL('feed-preview/view-'+p[7]/2+'.webp',root);
    fixed.style.clipPath='inset(0 '+(100-p[8])+'% 0 0)';thumb.append(fixed);
   }
   return thumb;
}
function updateFeedCount(){
 if(!feedListLink)return;
 try{
  const count=local().length;
  feedListLink.textContent=count?'視点リスト（'+count+'）':'視点リスト';
 }catch{feedListLink.textContent='視点リスト'}
}
if(feedListLink){
 if(visitor){
  const next=document.createElement('button');
  next.type='button';next.textContent='次の来場者へ';
  next.onclick=()=>{
   const url=new URL('index.html',root);url.searchParams.set('visit','new');
   location.replace(url.href);
  };
  document.querySelector('main').append(next);
 }
 fetch(new URL('publication.json',root)).then(r=>r.ok?r.json():null).then(config=>{
  if(config?.version!==1||!config.featured)return;
  const picks=parsePicks(JSON.stringify(config.featured));
  if(!picks.length)return;
  const guide=document.createElement('details'),heading=document.createElement('summary');
  guide.className='exhibitGuide';heading.textContent='主催者の見どころ（'+picks.length+'場面）';guide.append(heading);
  guide.addEventListener('toggle',()=>{
   if(!guide.open||guide.querySelector('nav'))return;
   const scenes=document.createElement('nav');scenes.setAttribute('aria-label','見どころの場面');
   for(const pick of picks){
    const entry=document.createElement('a'),title=document.createElement('strong'),meta=document.createElement('small');
    entry.href=link(pick);title.textContent=pick[6]||titles[pick[0]];
    meta.textContent=(pick[6]?titles[pick[0]]+' · ':'')+(pick[0]==='pass'?'1.32秒':(pick[2]+1)+'コマ目')+' · '+pick[1]/2+'°';
    if(pick[0]==='shot')meta.textContent=shotLabel(pick[1],pick[2]);
    entry.append(sceneThumbnail(pick),title,meta);scenes.append(entry);
   }
   const collection=document.createElement('a'),url=new URL('picks.html',root);
   url.hash=new URLSearchParams({list:JSON.stringify(picks)});
   collection.href=url.href;collection.textContent='視点集を開く →';guide.append(scenes,collection);
  });
  document.querySelector('article[data-work]').before(guide);
 }).catch(()=>{});
 updateFeedCount();
 addEventListener('pageshow',updateFeedCount);
 addEventListener('storage',event=>{if(event.key===key||event.key===null)updateFeedCount()});
}
export function savePick(item,onAdded){
 if(!valid(item))throw Error('Invalid pick');
 const list=local(),encoded=JSON.stringify(item);
 if(list.some(p=>{
  const match=p.slice();
  if(!item[6])match[6]='';
  return JSON.stringify(match)===encoded;
 }))return 'この視点はリストに追加済みです。';
 if(list.length>=8)return 'リストには8場面まで追加できます。';
 list.push(item);pickStorage().setItem(key,JSON.stringify(list));
 onAdded?.();
 updateFeedCount();
 return '視点リストに追加しました（'+list.length+' / 8）。';
}
function link(p){
 if(p[0]==='shot'){
  const url=new URL('shot-orbit.html',root);url.hash=new URLSearchParams({view:p[1],frame:p[2],camera:1,cut:1});return url;
 }
 const [work,a,f,x,y,follow,note]=p,url=new URL(work==='pass'?'pass/index.html':'brush.html',root);
 const state=new URLSearchParams({angle:a/2});
 if(work==='brush')state.set('frame',f);
 if(p.length===8)state.set('cameras','1');
 if(p.length===9){state.set('ref',p[7]/2);state.set('split',p[8])}
 if(x!==null){state.set('x',x);state.set('y',y);state.set('follow',follow?'1':'0');if(note)state.set('note',note)}
 url.hash=state;return url;
}
const add=document.querySelector('#addPick');
if(add&&self!==top){
 const listLink=document.querySelector('.exportButtons a[href$="picks.html"]');
 listLink.target='_top';
 document.querySelector('#feedReturn').target='_top';
}
if(add)add.onclick=()=>{
 try{
  const url=momentURL(),h=new URLSearchParams(url.hash.slice(1)),work=add.dataset.work;
  if(document.querySelector('#courtLoupe')?.open&&!h.has('x')){copyStatus.textContent='拡大画像の表示後に追加してください。';return}
  const item=[work,Number(h.get('angle'))*2,Number(h.get('frame')),h.has('x')?Number(h.get('x')):null,h.has('y')?Number(h.get('y')):null,h.get('follow')!=='0',h.get('note')||''];
  if(h.has('ref'))item.push(Number(h.get('ref'))*2,Number(h.get('split')));
  if(work==='brush'&&h.get('cameras')==='1')item.push('cameras');
  copyStatus.textContent=savePick(item);
 }catch{copyStatus.textContent='このブラウザーに視点リストを保存できませんでした。'}
};
if(document.querySelector('#picksList')){
 let items=[],selected=0;
 function saveOrder(next,index){
  try{pickStorage().setItem(key,JSON.stringify(next))}
  catch{picksStatus.textContent='変更を保存できませんでした。';return false}
  items=next;selected=index;render();picksStatus.textContent='リストを更新しました。';return true;
 }
 function render(){
  const shared=!!location.hash;
  const entry=items[selected],count=items.length;
  picksList.replaceChildren();picksPlayer.hidden=picksNav.hidden=!count;
  picksHeading.textContent=shared?'届いた視点リスト':'自分の視点リスト';
  picksCopy.hidden=shared||!count||['localhost','127.0.0.1','[::1]'].includes(location.hostname);
  picksSetup.hidden=shared||!count;
  picksFile.hidden=picksPosterFile.hidden=!count;
  picksImport.hidden=!shared||!count;
  picksPrev.disabled=selected===0;picksNext.disabled=selected>=count-1;
  if(!entry){picksPlayer.removeAttribute('src');picksPosition.textContent='';return}
  picksPosition.textContent=(selected+1)+' / '+count;
  items.forEach((p,i)=>{
   const li=document.createElement('li'),go=document.createElement('button');
   go.type='button';go.textContent=titles[p[0]]+'　'+(p[0]==='brush'?(p[2]+1)+'コマ目 · ':'')+p[1]/2+'°'+(p[6]?'　'+p[6]:'');
   if(p[0]==='shot')go.textContent=titles.shot+'　'+shotLabel(p[1],p[2])+(p[6]?'　'+p[6]:'');
   if(p.length===9)go.textContent+='（固定 '+p[7]/2+'°・境界 '+p[8]+'%）';
   if(p.length===8)go.textContent+='（撮影3視点）';
   const thumb=sceneThumbnail(p);
   go.prepend(thumb);go.className='pickScene';
   go.setAttribute('aria-current',String(i===selected));go.onclick=()=>{selected=i;render()};li.append(go);
   if(!shared){
    for(const [direction,label] of [[-1,'上へ'],[1,'下へ']]){
     const dest=i+direction,move=document.createElement('button');
     move.type='button';move.textContent=label;move.disabled=dest<0||dest>=count;
     move.setAttribute('aria-label',(i+1)+'番目を'+label);
     move.onclick=()=>{
      const next=items.slice();[next[i],next[dest]]=[next[dest],next[i]];
      if(saveOrder(next,next.indexOf(entry)))picksList.children[dest].querySelector('button').focus({preventScroll:true});
     };li.append(move);
    }
    const remove=document.createElement('button');remove.type='button';remove.textContent='外す';remove.setAttribute('aria-label',(i+1)+'番目をリストから外す');
    remove.onclick=()=>{const next=items.filter((_,n)=>n!==i);saveOrder(next,Math.max(0,Math.min(selected-(i<selected?1:0),next.length-1)))};li.append(remove);
    const editor=document.createElement('details'),toggle=document.createElement('summary');
    toggle.textContent=p[6]?'ひと言を編集':'ひと言を添える';
    const form=document.createElement('form'),label=document.createElement('label'),input=document.createElement('input'),submit=document.createElement('button');
    label.textContent='見てほしいところ';input.type='text';input.maxLength=36;input.value=p[6];label.append(input);
    submit.textContent='保存';form.append(label,submit);editor.append(toggle,form);li.append(editor);
    form.onsubmit=event=>{
     event.preventDefault();
     const changed=p.slice();changed[6]=input.value.trim();
     if(items.some((other,j)=>i!==j&&JSON.stringify(other)===JSON.stringify(changed))){
      picksStatus.textContent='同じ内容の視点がすでにあります。';return;
     }
     const next=items.slice();next[i]=changed;
     if(saveOrder(next,selected)){
      picksList.children[i].querySelector('summary').focus({preventScroll:true});
      picksStatus.textContent='ひと言を保存しました。';
     }
    };
   }
   picksList.append(li);
  });
  const url=link(entry).href;if(picksPlayer.getAttribute('src')!==url)picksPlayer.src=url;
 }
 function load(){
  picksManual.hidden=true;items=[];selected=0;
  try{items=location.hash?receivedPicks(location.hash):local();
   picksStatus.textContent=items.length?'':location.hash?'このリストには場面がありません。':'作品の「共有・保存」から、見せたい順に視点を追加できます。';
  }catch{picksStatus.textContent='視点リストを読み込めませんでした。'}
  render();
 }
 picksPrev.onclick=()=>{if(selected>0){selected--;render()}};
 picksNext.onclick=()=>{if(selected+1<items.length){selected++;render()}};
 picksImport.onclick=()=>{
  try{
   const prior=local(),seen=new Set(prior.map(p=>JSON.stringify(p))),merged=[...prior];
   for(const p of items){
    const id=JSON.stringify(p);if(!seen.has(id)){merged.push(p);seen.add(id)}
   }
   if(merged.length>8){picksStatus.textContent='取り込むと8場面を超えます。自分のリストに空きを作ってください。';return}
   pickStorage().setItem(key,JSON.stringify(merged));
   location.assign(new URL('picks.html',root));
  }catch{picksStatus.textContent='このブラウザーに保存できませんでした。'}
 };
 picksSetupExport.onclick=()=>{
  const url=URL.createObjectURL(new Blob([JSON.stringify({version:1,featured:items})],{type:'application/json'}));
  const a=document.createElement('a');a.href=url;a.download='RANGLE-展示の見どころ.json';a.click();setTimeout(()=>URL.revokeObjectURL(url),60000);
 };
 let generation=0,poster=null,posterURL='';
 posterClose.onclick=()=>posterDialog.close();
 posterDialog.onclose=()=>{
  generation++;poster=null;posterImage.hidden=posterShare.hidden=posterDownload.hidden=true;
  posterImage.removeAttribute('src');posterDownload.removeAttribute('href');
  if(posterURL)URL.revokeObjectURL(posterURL);posterURL='';
 };
 picksPosterFile.onclick=async()=>{
  const snapshot=items.slice(),ticket=++generation;
  posterDialog.showModal();posterStatus.textContent='画像を作成中…';
  try{
   const {picksPoster}=await import('./picks-poster.mjs');
   const {file,linked}=await picksPoster(snapshot,titles);
   if(ticket!==generation||!posterDialog.open)return;
   poster=file;posterURL=URL.createObjectURL(file);posterImage.src=posterURL;
   posterDownload.href=posterURL;posterDownload.download=file.name;
   posterImage.hidden=posterDownload.hidden=false;posterStatus.textContent=snapshot.length+'場面 · PNG'+(linked?' · リプレイのQR付き':'');
   posterShare.disabled=false;
   posterShare.hidden=!(navigator.share&&navigator.canShare?.({files:[file]}));
  }catch{if(ticket===generation)posterStatus.textContent='画像を準備できませんでした。閉じてからもう一度お試しください。'}
 };
 posterShare.onclick=async()=>{
  if(!poster)return;
  const ticket=generation;posterShare.disabled=true;
  try{await navigator.share({files:[poster]})}
  catch(error){if(ticket===generation&&error.name!=='AbortError')posterStatus.textContent='共有先を開けませんでした。PNGを保存して添付できます。'}
  finally{if(ticket===generation)posterShare.disabled=false}
 };
 picksFile.onclick=async()=>{
  const snapshot=items.slice();picksFile.disabled=true;picksStatus.textContent='画像をまとめています…';
  try{const {exportPicks}=await import('./export-picks.mjs');await exportPicks(snapshot,titles);picksStatus.textContent='オフラインで開ける視点集を保存しました。'}
  catch{picksStatus.textContent='画像を保存できませんでした。もう一度お試しください。'}
  finally{picksFile.disabled=false}
 };
 picksCopy.onclick=async()=>{const url=new URL('picks.html',root);url.hash=new URLSearchParams({list:JSON.stringify(items)});
  try{await navigator.clipboard.writeText(url.href);picksStatus.textContent='リストのリンクをコピーしました。'}
  catch{picksManual.hidden=false;picksManual.value=url.href;picksManual.select()}
 };
 addEventListener('hashchange',()=>{if(posterDialog.open)posterDialog.close();load()});addEventListener('pageshow',load);
 addEventListener('storage',e=>{if(e.key===key&&!location.hash)load()});load();
}
