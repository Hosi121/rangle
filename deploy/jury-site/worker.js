/* The build prepends the bounded route catalog, clip metadata, and end time. */
function rangeFor(value, size) {
  if (!value) return null;
  const parts = /^bytes=(\d*)-(\d*)$/.exec(value);
  if (!parts || !(parts[1] || parts[2])) return false;
  const start = parts[1] ? Number(parts[1]) : Math.max(0, size - Number(parts[2]));
  const end = parts[1] && parts[2] ? Math.min(Number(parts[2]), size - 1) : size - 1;
  return start <= end && start < size ? {offset:start, length:end-start+1} : false;
}
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const headers = new Headers({'Cache-Control':'private, no-store','X-Robots-Tag':'noindex'});
    if (Date.now() >= deadline) return new Response('デモの公開は終了しました。',{status:410,headers});
    if (!['GET','HEAD'].includes(request.method)) return new Response(null,{status:405,headers});
    if (url.pathname === '/') {
      url.pathname = '/demo/';
      return Response.redirect(url.href,302);
    }
    const query = url.searchParams;
    if (url.pathname === '/api/v1/clips') {
      const rows = clips.filter(c => (!query.get('tag') || c.tags.includes(query.get('tag'))) &&
        [c.title,c.sport,...c.tags].join(' ').includes(query.get('q') || ''));
      return Response.json({clips:rows.slice(0,Number(query.get('limit') || 20))},{headers});
    }
    if (url.pathname.startsWith('/api/v1/clips/')) {
      const clip = clips.find(c => c.id === url.pathname.slice('/api/v1/clips/'.length));
      if (clip) return Response.json(clip,{headers});
    }
    if (url.pathname === '/api/v1/me') return new Response(null,{status:401,headers});
    const path = url.pathname.endsWith('/') ? url.pathname+'index.html' : url.pathname;
    if (!Object.hasOwn(routes,path)) return new Response(null,{status:404,headers});
    const [digest,size,type] = routes[path];
    const range = rangeFor(request.headers.get('range'),size);
    headers.set('Content-Type',type);
    headers.set('Accept-Ranges','bytes');
    if (range === false) {
      headers.set('Content-Range','bytes */'+size);
      return new Response(null,{status:416,headers});
    }
    if (range) headers.set('Content-Range',`bytes ${range.offset}-${range.offset+range.length-1}/${size}`);
    headers.set('Content-Length',String(range ? range.length : size));
    const init = {status:range ? 206 : 200,headers};
    if (request.method === 'HEAD') return new Response(null,init);
    const object = await env.BUCKET.get(digest,range ? {range} : {});
    if (!object) return new Response(null,{status:503,headers:{'Cache-Control':'no-store'}});
    return new Response(object.body,init);
  }
};
