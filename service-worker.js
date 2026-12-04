// Sile Walking · App iscrizioni · service worker
// Pagina e file dell'app: prima la rete (così gli aggiornamenti arrivano subito), poi la copia salvata.
// Immagini pubbliche (locandine, foto): prima la copia salvata, per risparmiare traffico.
// Le chiamate al database non vengono mai salvate.
const VERSIONE = 'isc-app-v1';
const IMMAGINI = 'isc-img';
const GUSCIO = ['./', './index.html', './manifest.json', './icons/icon-192.png', './icons/icon-512.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(VERSIONE).then(c => c.addAll(GUSCIO)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', e => {
  e.waitUntil(
    caches.keys()
      .then(k => Promise.all(k.filter(x => x.startsWith('isc-app-') && x !== VERSIONE).map(x => caches.delete(x))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', e => {
  if (e.request.method !== 'GET') return;
  const u = new URL(e.request.url);

  if (u.pathname.includes('/storage/v1/object/public/')) {
    e.respondWith(caches.open(IMMAGINI).then(async c => {
      const salvata = await c.match(e.request);
      if (salvata) return salvata;
      const r = await fetch(e.request);
      if (r.ok) c.put(e.request, r.clone());
      return r;
    }));
    return;
  }

  if (u.origin === self.location.origin) {
    e.respondWith(
      fetch(e.request)
        .then(r => { const copia = r.clone(); caches.open(VERSIONE).then(c => c.put(e.request, copia)); return r; })
        .catch(() => caches.match(e.request).then(r => r || caches.match('./index.html')))
    );
  }
});
