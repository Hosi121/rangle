export function publicationLink(value){
 if(!value||typeof value!=='object')return null;
 const {organizer,label,url}=value;
 if(![organizer,label,url].every(s=>typeof s==='string'&&s.trim()))return null;
 if(organizer.length>60||label.length>48||url.length>2048)return null;
 try{
  const address=new URL(url);
  if(address.protocol!=='https:'||address.username||address.password)return null;
  return {organizer:organizer.trim(),label:label.trim(),url:address.href};
 }catch{return null}
}

export function campaignDestination(entry,work,campaign,medium='referral'){
 if(!entry||!['pass','brush','shot'].includes(work))return null;
 if(campaign===undefined||campaign==='')return entry.url;
 if(typeof campaign!=='string'||!campaign.trim()||campaign.length>80)return null;
 const url=new URL(entry.url);
 for(const [key,value] of Object.entries({utm_source:'rangle',utm_medium:medium,utm_campaign:campaign.trim(),utm_content:work})){
  url.searchParams.set(key,value);
 }
 return url.href;
}

export function showPublicationLink(container,entry,destination){
 destination=destination===undefined?entry?.url:destination;
 container.replaceChildren();container.hidden=!entry||!destination;
 if(container.hidden)return;
 const name=document.createElement('span'),link=document.createElement('a');
 name.textContent=entry.organizer;link.textContent=entry.label+' ↗';link.href=destination;
 link.target='_blank';link.rel='noopener noreferrer';container.append(name,link);
}

const slot=document.querySelector('[data-publication-work]');
function addPhoneLink(container,entry,destination,hasCampaign,record){
 const open=document.createElement('button'),dialog=document.createElement('dialog');
 const close=document.createElement('button'),title=document.createElement('strong');
 const image=document.createElement('canvas'),host=document.createElement('small');
 const address=new URL(destination);
 if(hasCampaign)address.searchParams.set('utm_medium','qr');
 open.type=close.type='button';open.textContent='スマホで開く';close.textContent='閉じる';
 title.textContent=entry.label;dialog.setAttribute('aria-label',entry.label+'のQRコード');
 image.setAttribute('role','img');image.setAttribute('aria-label','案内先のQRコード');
 host.textContent=address.hostname;
 dialog.className='publication-qr';dialog.append(title,image,host,close);container.append(open,dialog);
 let ready=false;
 open.onclick=async()=>{
  open.disabled=true;
  try{
   if(!ready){
    const {default:makeQR}=await import('./vendor/qrcode-generator/qrcode.mjs');
    const qr=makeQR(0,'M');qr.addData(address.href);qr.make();
    const n=qr.getModuleCount(),unit=Math.max(4,Math.floor(440/(n+8)));
    image.width=image.height=(n+8)*unit;
    const ctx=image.getContext('2d');ctx.fillStyle='white';ctx.fillRect(0,0,image.width,image.height);
    ctx.fillStyle='black';
    for(let y=0;y<n;y++)for(let x=0;x<n;x++)if(qr.isDark(y,x))ctx.fillRect((x+4)*unit,(y+4)*unit,unit,unit);
    ready=true;
   }
   dialog.showModal();record?.('qr');
  }catch{
   host.textContent='QRコードを表示できませんでした。案内リンクから開いてください。';
   image.hidden=true;if(!dialog.open)dialog.showModal();
  }finally{open.disabled=false}
 };
 close.onclick=()=>dialog.close();
 dialog.onclose=()=>{image.hidden=false;host.textContent=address.hostname;open.focus({preventScroll:true})};
}
export function workRecorder(work,instance=Array.from(crypto.getRandomValues(new Uint32Array(4))).join('-')){
 const sent=new Set();
 function record(action){
  if(sent.has(action))return;
  sent.add(action);
  fetch(new URL('rangle-events',import.meta.url),{method:'POST',keepalive:true,
   headers:{'Content-Type':'application/json'},body:JSON.stringify({instance,event:work+'_'+action})})
   .then(r=>{if(!r.ok)sent.delete(action)}).catch(()=>sent.delete(action));
 }
 return record;
}
function measureLink(link,send){
 const record=action=>send('link_'+action);
 const observer=new IntersectionObserver(entries=>{
  if(entries.some(entry=>entry.isIntersecting&&entry.intersectionRatio>=.5)&&!document.hidden)record('shown');
 },{threshold:[.5]});
 observer.observe(link);
 document.addEventListener('visibilitychange',()=>{
  if(!document.hidden){observer.unobserve(link);observer.observe(link)}
 });
 function activate(e){if(e.type==='click'||e.button===1)record('opened')}
 link.addEventListener('click',activate);link.addEventListener('auxclick',activate);
 return record;
}
export const publicationReady=slot?fetch(new URL('publication.json',import.meta.url),{credentials:'same-origin',signal:AbortSignal.timeout(4000)}).then(async response=>{
  if(!response.ok)return;
  const config=await response.json();if(config.version!==1)return;
  const work=slot.dataset.publicationWork,entry=publicationLink(config.works?.[work]);
  const send=workRecorder(work);
  if(config.measureReplay===true)window.rangleObserveRendered?.(event=>{
   if(event==='displayed'||event==='angle_changed')send('replay_'+event);
  });
  showPublicationLink(slot,entry,campaignDestination(entry,work,config.campaign));
  if(entry&&work==='shot'&&config.works.shot.videoCard===true)slot.dataset.videoDestination=campaignDestination(entry,work,config.campaign,'video_qr')||'';
  const link=slot.querySelector('a');
  if(link && ['pass','brush','shot'].includes(work)){
   const record=config.measurePublicationLinks===true ? measureLink(link,send) : null;
   addPhoneLink(slot,entry,link.href,Boolean(config.campaign?.trim()),record);
  }
  return config;
 }).catch(()=>null):Promise.resolve(null);
