const N='spot-18',F=['./','config.js','app.webmanifest','icon-192.png','jspdf.min.js','jspdf-table.min.js','help.html','help/join.jpg','help/board.jpg','help/machine.jpg','help/paste.jpg','help/form.jpg','help/list.jpg'];
self.addEventListener('install',e=>{self.skipWaiting();e.waitUntil(caches.open(N).then(c=>c.addAll(F.map(f=>new Request(f,{cache:'reload'})))))});
self.addEventListener('activate',e=>e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==N&&x.startsWith('spot-')).map(x=>caches.delete(x)))).then(()=>clients.claim())));
self.addEventListener('fetch',e=>{const u=new URL(e.request.url);if(e.request.method!=='GET'||u.origin!==location.origin||u.pathname.includes('/man/'))return;
 e.respondWith(fetch(e.request.url,{cache:'no-cache'}).then(r=>{if(r.ok){const c=r.clone();caches.open(N).then(x=>x.put(u.pathname.endsWith('/')?'./':e.request,c))}return r}).catch(()=>caches.open(N).then(c=>c.match(e.request).then(r=>r||c.match('./')))))});
