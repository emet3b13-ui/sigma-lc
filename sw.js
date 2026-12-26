/* SigmaFlow — Service Worker بسيط (v5.15)
   النطاق: نفس مجلد التطبيق (يُسجَّل بمسار نسبي ./sw.js من index.html).
   - التنقل (الصفحات): الأحدث من الشبكة أولاً، والكاش احتياطياً عند انقطاع الاتصال.
   - الملفات الثابتة (الشعار/الأيقونات/المانيفست): من الكاش أولاً.
   - أي إصدار جديد يمسح الكاش القديم عند التفعيل. */
const CACHE = 'sigma-lc-v5.102';
const SHELL = [
  './index.html',
  './manifest.webmanifest',
  './icon-192.png',
  './icon-512.png',
  './icon-180.png',
  './icon-maskable-192.png',
  './icon-maskable-512.png',
  './images/logo.jpg',
  './images/sigmaflow-icon.png',
  './images/sigmaflow-lockup.png'
];

self.addEventListener('install', (e) => {
  e.waitUntil(
    caches.open(CACHE).then((c) => c.addAll(SHELL)).catch(() => {})
  );
  self.skipWaiting();
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys().then((keys) =>
      Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k)))
    )
  );
  self.clients.claim();
});

self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return; // لا نتدخل في طلبات خارجية (CDN/Supabase)
  if (req.mode === 'navigate') {
    e.respondWith(
      fetch(req)
        .then((res) => {
          const copy = res.clone();
          caches.open(CACHE).then((c) => c.put('./index.html', copy)).catch(() => {});
          return res;
        })
        .catch(() => caches.match('./index.html'))
    );
    return;
  }
  e.respondWith(
    caches.match(req).then(
      (hit) =>
        hit ||
        fetch(req).then((res) => {
          if (res && res.ok) {
            const copy = res.clone();
            caches.open(CACHE).then((c) => c.put(req, copy)).catch(() => {});
          }
          return res;
        })
    )
  );
});
