// ===== versione iPhone/iPad: sostituti web delle funzioni dell'app Android (file in IndexedDB, serviti dal service worker)
(function(){
const DB=()=>new Promise((res,rej)=>{const r=indexedDB.open("anest_files",1);r.onupgradeneeded=()=>r.result.createObjectStore("f");r.onsuccess=()=>res(r.result);r.onerror=()=>rej(r.error)});
const put=async(k,v)=>{const d=await DB();return new Promise((res,rej)=>{const t=d.transaction("f","readwrite");t.objectStore("f").put(v,k);t.oncomplete=res;t.onerror=()=>rej(t.error)})};
const del=async k=>{const d=await DB();d.transaction("f","readwrite").objectStore("f").delete(k)};
const safe=n=>n.replace(/[^A-Za-z0-9._-]/g,"_");
const pick=(accept,multi)=>new Promise(res=>{const i=document.createElement("input");i.type="file";i.accept=accept;i.multiple=multi;i.style.display="none";document.body.appendChild(i);i.onchange=()=>{res([...i.files]);i.remove()};i.click()});
const MIME={jpg:"image/jpeg",jpeg:"image/jpeg",png:"image/png",webp:"image/webp",mp4:"video/mp4",pdf:"application/pdf"};
const mime=n=>MIME[(n.split(".").pop()||"").toLowerCase()]||"application/octet-stream";
async function unzip(file,rx){rx=rx||/\.(jpe?g|png|webp|mp4)$/i;const b=new Uint8Array(await file.arrayBuffer()),v=new DataView(b.buffer),out=[];let e=b.length-22;while(e>=0&&v.getUint32(e,true)!==0x06054b50)e--;if(e<0)return out;
 let p=v.getUint32(e+16,true);const n=v.getUint16(e+10,true);
 for(let i=0;i<n;i++){const meth=v.getUint16(p+10,true),csz=v.getUint32(p+20,true),nl=v.getUint16(p+28,true),xl=v.getUint16(p+30,true),cl=v.getUint16(p+32,true),off=v.getUint32(p+42,true),name=new TextDecoder().decode(b.subarray(p+46,p+46+nl));p+=46+nl+xl+cl;
  const base=name.split("/").pop();if(!base||base.startsWith(".")||name.includes("__MACOSX")||!rx.test(base))continue;
  const ds=off+30+v.getUint16(off+26,true)+v.getUint16(off+28,true),raw=b.subarray(ds,ds+csz);let data;
  if(meth===0)data=raw;else if(meth===8){const st=new Blob([raw]).stream().pipeThrough(new DecompressionStream("deflate-raw"));data=new Uint8Array(await new Response(st).arrayBuffer())}else continue;
  out.push(new File([data],base,{type:mime(base)}))}
 return out}
async function store(files,prefix){const r=[];for(const f of files){const id=prefix+Date.now().toString(36)+Math.random().toString(36).slice(2,6)+"_"+safe(f.name);await put(id,new Blob([await f.arrayBuffer()],{type:f.type||mime(f.name)}));r.push({name:f.name,file:id,size:f.size||0})}return r}
function viewer(url,title){const o=document.createElement("div");o.style.cssText="position:fixed;inset:0;z-index:9999;background:#000;display:flex;flex-direction:column";
 o.innerHTML=`<div style="display:flex;align-items:center;gap:8px;padding:calc(env(safe-area-inset-top) + 6px) 10px 6px;background:#111;color:#fff"><b style="flex:1;font:600 15px system-ui;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${title||"PDF"}</b><button style="font:600 16px system-ui;background:#333;color:#fff;border:0;border-radius:10px;padding:8px 14px">✕</button></div><iframe src="${url}" style="flex:1;border:0;background:#fff;width:100%"></iframe>`;
 o.querySelector("button").onclick=()=>o.remove();document.body.appendChild(o)}
window.AndroidApp={web:true,
 pickPdf(key){pick(key?"application/pdf,.pdf":"application/pdf,.pdf,.zip,application/zip",!key).then(async fs=>{if(!fs.length)return;let all=[];for(const f of fs){if(/\.zip$/i.test(f.name)){try{all=all.concat(await unzip(f,/\.pdf$/i))}catch(e){const s=document.getElementById("pdfSt");if(s)s.textContent="Non riesco ad aprire lo ZIP: "+e.message}}else all.push(f)}const r=await store(all,"pdf_");window.onPdfs&&window.onPdfs(key,r)})},
 openPdf(f){if(f)viewer("userimg/"+encodeURIComponent(f),"Linea guida")},
 deletePdf(f){if(f)del(f)},
 pickImg(key){pick("image/*,video/mp4,.zip,application/zip",true).then(async fs=>{if(!fs.length)return;const st=document.getElementById("teeImpS");if(st)st.textContent="Importazione in corso…";let all=[];
  for(const f of fs){if(/\.zip$/i.test(f.name)){try{all=all.concat(await unzip(f))}catch(e){if(st)st.textContent="Non riesco ad aprire lo ZIP: "+e.message}}else all.push(key&&!/tee/i.test(f.name)?new File([f],key+"_"+f.name,{type:f.type}):f)}
  const r=await store(all,"img_");window.onImgs&&window.onImgs(r)})},
 deleteImg(f){if(f)del(f)},
 saveFile(name,text){const a=document.createElement("a");a.href=URL.createObjectURL(new Blob([text],{type:"application/json"}));a.download=name;document.body.appendChild(a);a.click();setTimeout(()=>{URL.revokeObjectURL(a.href);a.remove()},2000)},
 print(){window.print()}};
try{navigator.storage&&navigator.storage.persist&&navigator.storage.persist()}catch(e){}
})();
