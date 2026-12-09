import {shotLabel,shotPicture} from './shot-pick.mjs';
const root=new URL('./',import.meta.url);
async function picture(path){
 const image=new Image();image.src=new URL(path,root);await image.decode();return image;
}
const passName=half=>String(half+24).padStart(2,'0')+'.webp';
const typeface='"Yu Gothic UI",Meiryo,sans-serif';
async function collectionQR(items){
 const host=root.hostname.toLowerCase().replace(/\.$/,'');
 if(root.protocol!=='https:'||!host.includes('.')||host.startsWith('[')||/^\d+\.\d+\.\d+\.\d+$/.test(host)||/\.(?:localhost|local|internal|test)$/.test(host))return null;
 const bytes=new TextEncoder().encode(JSON.stringify(items));
 const url=new URL('picks.html',root);
 url.hash='p='+btoa(String.fromCharCode(...bytes)).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
 try{
  const {default:makeQR}=await import('./vendor/qrcode-generator/qrcode.mjs');
  const qr=makeQR(0,'M');qr.addData(url.href);qr.make();return qr;
 }catch{return null}
}
export async function picksPoster(items,titles){
 const c=document.createElement('canvas');
 c.width=768;
 const sceneHeight=([,,,,,,note])=>note?468:402;
 const works=new Set(items.map(p=>p[0]));
 const qr=await collectionQR(items),modules=qr?qr.getModuleCount():0;
 const qrSide=qr?(modules+8)*4:0;
 c.height=(qr?qrSide+86:0)+106+items.reduce((sum,p)=>sum+sceneHeight(p),0)+works.size*45+35;
 const g=c.getContext('2d');
 const ink='#182821',paper='#f5f3ed';
 function text(value,x,y,font,color=ink){g.fillStyle=color;g.font=font;g.fillText(value,x,y)}
 function line(y){g.fillStyle='#aeb8ac';g.fillRect(24,y,720,1)}
 function inset(image,x,y,w,h){
  g.fillStyle=paper;g.fillRect(x-3,y-3,w+6,h+6);g.drawImage(image,x,y,w,h);
 }
 g.fillStyle=paper;g.fillRect(0,0,c.width,c.height);
 text('RANGLE',24,70,'italic 900 61px Arial');
 text('視点集',635,66,'700 32px '+typeface);line(88);
 let top=106;
 for(const item of items){
  const [work,half,frame,x,y,,note,ref,split]=item,angle=half/2,pass=work==='pass';
  const heading=titles[work],baseline=top+33;
  text(heading,24,baseline,'700 33px '+typeface);
  const time=pass?'1.32秒':(frame+1)+'コマ目';
  const meta=work==='shot'?shotLabel(half,frame):(item.length===9?ref/2+'° ｜ '+angle+'°':angle+'°')+'   '+time;
  g.textAlign='right';text(meta,744,baseline,'600 24px '+typeface);g.textAlign='left';
  const py=top+49,h=332;
  const im=work==='shot'?await shotPicture(half,frame):await picture(pass?'pass/hold/'+passName(half):'motion/brush/'+frame+'.webp');
  const w=h*im.width/im.height,left=(c.width-w)/2;
  g.fillStyle='#1a231e';g.fillRect(24,py,720,h);g.drawImage(im,left,py,w,h);
  if(pass&&item.length===9){
   const base=await picture('pass/hold/'+passName(ref)),edge=w*split/100;
   g.save();g.beginPath();g.rect(left,py,edge,h);g.clip();g.drawImage(base,left,py,w,h);g.restore();
   if(split>0&&split<100){g.fillStyle=paper;g.fillRect(left+edge-1,py,2,h)}
  }
  if(pass&&x!==null){
   const detail=await picture('pass/detail/'+passName(half));
   g.fillStyle=paper;g.fillRect(522,py+5,216,124);
   g.drawImage(detail,x-160,y-90,320,180,525,py+8,210,118);
  }
  if(work==='brush'){
   inset(await picture('brush-stills/'+angle+'/'+frame+'.webp'),552,py+8,184,166);
   if(ref==='cameras'){
    for(const [i,cam] of [21,25].entries())
     inset(await picture('camera-views/'+cam+'/'+frame+'.webp'),32,py+8+i*157,148,111);
   }
  }
  if(note){
   let row='',y=top+414;
   g.font='600 25px '+typeface;
   for(const ch of note){
    if(row&&g.measureText(row+ch).width>698){text(row,38,y,g.font);row='';y+=31}
    row+=ch;
   }
   text(row,38,y,g.font);g.fillStyle='#28604b';g.fillRect(24,top+391,4,y-top-384);
  }
  top+=sceneHeight(item);line(top-7);
 }
 if(qr){
  text('この視点でリプレイを開く',24,top+32,'700 27px '+typeface);
  const left=Math.floor((c.width-qrSide)/2),y=top+46;
  g.fillStyle='white';g.fillRect(left,y,qrSide,qrSide);g.fillStyle='#101713';
  for(let r=0;r<modules;r++)for(let col=0;col<modules;col++)if(qr.isDark(r,col))g.fillRect(left+(col+4)*4,y+(r+4)*4,4,4);
  top+=qrSide+86;line(top-7);
 }
 for(const work of works){
  const pass=work==='pass';
  text(work==='shot'?'VRU Basketball Guangzhou · AVS-VRU / Jiahao Wu et al.':pass?'VRU Basketball Long360 · AVS-VRU / Jiahao Wu, Jie Liang et al.':'PaintUnicorn · Eva Dubar, Daniele Bonatto, Sarah Dury, Gauthier Lafruit',24,top+16,'16px Arial');
  text(work!=='brush'?'huggingface.co/datasets/BestWJH/VRU_Basketball':'zenodo.org/records/16317040',24,top+35,'16px Arial');top+=45;
 }
 text('CC BY 4.0 · creativecommons.org/licenses/by/4.0/ · RANGLEによる視点再構成・編集',24,top+21,'15px '+typeface);
 const blob=await new Promise(resolve=>c.toBlob(resolve,'image/png'));
 if(!blob)throw Error('PNG encoding failed');
 return {file:new File([blob],'RANGLE-視点集-'+items.length+'場面.png',{type:'image/png'}),linked:!!qr};
}
