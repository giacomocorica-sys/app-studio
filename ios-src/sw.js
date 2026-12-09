const C="anest-ios-v1";
self.addEventListener("install",e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>c.addAll(["./","manifest.json","icon-180.png","icon-512.png"])))});
self.addEventListener("activate",e=>e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==C&&x.startsWith("anest-ios")).map(x=>caches.delete(x)))).then(()=>self.clients.claim())));
const DB=()=>new Promise((res,rej)=>{const r=indexedDB.open("anest_files",1);r.onupgradeneeded=()=>r.result.createObjectStore("f");r.onsuccess=()=>res(r.result);r.onerror=()=>rej(r.error)});
const get=async k=>{const d=await DB();return new Promise(res=>{const q=d.transaction("f").objectStore("f").get(k);q.onsuccess=()=>res(q.result);q.onerror=()=>res(null)})};
async function file(req,name){const b=await get(name);if(!b)return new Response("Non trovato",{status:404});const size=b.size,rg=req.headers.get("range");
 if(rg){const m=/bytes=(\d*)-(\d*)/.exec(rg),s=m[1]?+m[1]:0,e=m[2]?Math.min(+m[2],size-1):size-1;return new Response(b.slice(s,e+1),{status:206,headers:{"Content-Type":b.type,"Content-Range":`bytes ${s}-${e}/${size}`,"Content-Length":String(e-s+1),"Accept-Ranges":"bytes"}})}
 return new Response(b,{headers:{"Content-Type":b.type,"Content-Length":String(size),"Accept-Ranges":"bytes"}})}
self.addEventListener("fetch",e=>{const u=new URL(e.request.url);
 const i=u.pathname.indexOf("/userimg/");if(u.origin===location.origin&&i>=0){e.respondWith(file(e.request,decodeURIComponent(u.pathname.slice(i+9))));return}
 if(e.request.method!=="GET")return;
 if(/fonts\.(googleapis|gstatic)\.com$/.test(u.hostname)){e.respondWith(caches.open(C).then(async c=>{const h=await c.match(e.request);if(h)return h;const r=await fetch(e.request);if(r.ok||r.type==="opaque")c.put(e.request,r.clone());return r}));return}
 if(u.origin===location.origin)e.respondWith(fetch(e.request,{cache:"no-store"}).then(r=>{if(r.ok){const cl=r.clone();caches.open(C).then(c=>c.put(e.request,cl))}return r}).catch(()=>caches.match(e.request,{ignoreSearch:true})))});
