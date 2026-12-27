// Service worker mínimo: permite instalar la app y abrirla sin conexión.
// Siempre intenta la red primero (así cada cambio llega enseguida) y usa la copia guardada solo si no hay internet.
importScripts('idiomas.js'); // para traducir los avisos si la persona usa la app en inglés
const CACHE = 'simviosis-v4', IDIOMA = 'simviosis-idioma';
const SHELL = ['./', './index.html', './config.js', './idiomas.js', './vendor/supabase.js', './manifest.webmanifest', './icons/icon-192.png'];
self.addEventListener('install', e => { e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL)).then(() => self.skipWaiting())); });
self.addEventListener('activate', e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE && k !== IDIOMA).map(k => caches.delete(k)))).then(() => self.clients.claim())); });
self.addEventListener('fetch', e => {
  const u = new URL(e.request.url);
  if (e.request.method !== 'GET' || u.origin !== location.origin) return; // la base de datos nunca se guarda en caché
  e.respondWith(fetch(e.request, { cache: 'no-cache' }).then(r => { const c = r.clone(); caches.open(CACHE).then(k => k.put(e.request, c)); return r; }).catch(() => caches.match(e.request)));
});

// Avisos (recordatorio del turno de mañana).
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch { d = { body: e.data.text() }; }
  const host = /#host/.test(d.url || ''); // los avisos del panel de host van siempre en español
  const idioma = host ? Promise.resolve('es') : caches.open(IDIOMA).then(c => c.match('./idioma')).then(r => r ? r.text() : 'es').catch(() => 'es');
  e.waitUntil(idioma.then(i => self.registration.showNotification(SimIdiomas.traducir(i, d.title) || 'Simviosis', { body: SimIdiomas.traducir(i, d.body) || '', icon: 'icons/icon-192.png', badge: 'icons/icon-192.png', tag: d.tag, data: { url: d.url || './' } })));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  e.waitUntil(clients.matchAll({ type: 'window', includeUncontrolled: true }).then(ws => {
    for (const w of ws) if ('focus' in w) return w.focus();
    return clients.openWindow((e.notification.data && e.notification.data.url) || './');
  }));
});
