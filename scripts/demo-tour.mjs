if(new URLSearchParams(location.search).get('tour')==='1'){
 const root=new URL('./',import.meta.url);
 const stops=[
  {page:'pass/index.html',name:'パス',start:'angle=-6.5'},
  {page:'shot-study.html',name:'シュート',start:'frame=205&camera=20&view=model'},
  {page:'brush.html',name:'アトリエ',start:'frame=7&angle=9'}
 ];
 const index=stops.findIndex(stop=>new URL(stop.page,root).pathname===location.pathname);
 if(index>=0){
  const nav=document.createElement('nav'),label=document.createElement('span'),next=document.createElement('a');
  nav.className='demoTour';nav.setAttribute('aria-label','デモの進行');
  label.textContent=(index+1)+' / '+stops.length+'　'+stops[index].name;
  const following=stops[index+1];
  next.textContent=following?following.name+'を見る →':'フィードを開く →';
  next.href=new URL(following?following.page+'?tour=1#'+following.start:'index.html',root);
  nav.append(label,next);document.querySelector('header').after(nav);
  async function recordStop(){
   const {exhibitInstance}=await import('./picks.mjs');
   if(!exhibitInstance)return;
   const response=await fetch(new URL('publication.json',root),{cache:'no-store'});
   if(!response.ok||(await response.json()).measureFeed!==true)return;
   const {workRecorder}=await import('./publication-link.mjs');
   workRecorder('tour',exhibitInstance)(['pass','shot','brush'][index]);
  }
  recordStop().catch(()=>{});

 }
}
