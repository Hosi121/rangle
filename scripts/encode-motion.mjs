const muxerLibrary = () => new Promise((resolve, reject) => {
  if (window.Mp4Muxer) return resolve(window.Mp4Muxer);
  const script = document.createElement('script');
  script.src = new URL('./vendor/mp4-muxer/mp4-muxer.js', import.meta.url).href;
  script.onload = () => resolve(window.Mp4Muxer);
  script.onerror = () => reject(Error('MP4 writer unavailable'));
  document.head.append(script);
});
let library;
function motionBitrate(canvas) {
  if (canvas.width===1920 && canvas.height===1200) return 12_000_000;
  return canvas.width===1080 && canvas.height===1080 ? 6_750_000 : 3_000_000;
}
export async function encodeMotion(canvas, paint, count, fps) {
  if (!window.VideoEncoder || !window.VideoFrame) return null;
  const blocks=Math.ceil(canvas.width/16)*Math.ceil(canvas.height/16);
  const config = {codec:blocks>8192?'avc1.420032':blocks>3600?'avc1.420028':'avc1.42001f',width:canvas.width,height:canvas.height,
    bitrate:motionBitrate(canvas),framerate:fps,latencyMode:'realtime',avc:{format:'avc'}};
  if (!(await VideoEncoder.isConfigSupported(config)).supported) return null;
  library ??= muxerLibrary().catch(e => {library=null;throw e});
  const {Muxer,ArrayBufferTarget} = await library;
  const target = new ArrayBufferTarget();
  const muxer = new Muxer({target,video:{codec:'avc',width:canvas.width,height:canvas.height,frameRate:fps},fastStart:'in-memory'});
  let failure, written=0;
  const encoder = new VideoEncoder({
    output(chunk,meta) {try{muxer.addVideoChunk(chunk,meta);written++}catch(e){failure=e}},
    error(e) {failure=e}
  });
  try {
    encoder.configure(config);
    for(let i=0;i<count;i++){
      if(failure)throw failure;
      await paint(i);
      const timestamp=Math.round(i*1_000_000/fps);
      const frame=new VideoFrame(canvas,{timestamp,duration:Math.round((i+1)*1_000_000/fps)-timestamp});
      try{encoder.encode(frame,{keyFrame:i%fps===0})}finally{frame.close()}
      if(encoder.encodeQueueSize>=6)await encoder.flush();
    }
    await encoder.flush();
    if(failure||written!==count)throw failure||Error('Incomplete frame sequence');
    muxer.finalize();
    return new Blob([target.buffer],{type:'video/mp4'});
  }finally{if(encoder.state!=='closed')encoder.close()}
}

export function recordingCodec(large=false){
 return window.MediaRecorder&&[large?'video/mp4;codecs=avc1.42E032':'video/mp4;codecs=avc1.42E028','video/mp4;codecs=avc1','video/webm;codecs=vp9'].find(type=>MediaRecorder.isTypeSupported(type));
}
export async function recordMotion(c,paint,frames,fps,signal){
 const codec=recordingCodec(c.width===1920 && c.height===1200);
 let stream,recorder;
 try{
   let blob;
   try{blob=await encodeMotion(c,paint,frames,fps)}catch{signal?.throwIfAborted();blob=null}
   if(!blob){
   if(!codec||!c.captureStream)throw Error();
   await paint(0);stream=c.captureStream(fps);recorder=new MediaRecorder(stream,{mimeType:codec,videoBitsPerSecond:motionBitrate(c)});
   const chunks=[];recorder.ondataavailable=e=>{if(e.data.size)chunks.push(e.data)};
   const recording=new Promise((resolve,reject)=>{recorder.onstop=resolve;recorder.onerror=reject});
   recorder.start();
   const started=performance.now();
   for(let i=0;i<frames;i++){
    if(document.hidden)throw Error();
    await paint(i);await new Promise(r=>setTimeout(r,Math.max(0,started+(i+1)*1000/fps-performance.now())));
   }
   recorder.stop();await recording;
   blob=new Blob(chunks,{type:codec.split(';')[0]});
   }

   if(!blob.size)throw Error('Empty video');
   return blob;
 }finally{if(recorder?.state==='recording')recorder.stop();stream?.getTracks().forEach(t=>t.stop())}
}

export function offerVideoShare(button,status,blob,name,selection){
 button.hidden=true;button.onclick=null;
 if(typeof navigator.share!=='function'||typeof navigator.canShare!=='function')return;
 const file=new File([blob],name,{type:blob.type});
 const payload={files:[file]};
 try{if(!navigator.canShare(payload))return}catch{return}
 button.textContent=selection+'の動画を共有';
 button.disabled=false;button.hidden=false;
 button.onclick=async()=>{
  button.disabled=true;
  try{
   await navigator.share(payload);
   status.textContent='共有メニューでの操作が終了しました。';
  }catch(error){
   status.textContent=error.name==='AbortError'?'共有を取り消しました。':'共有できませんでした。保存した動画をお使いください。';
  }finally{button.disabled=false}
 };
}
