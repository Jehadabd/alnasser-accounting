// رسائل المالك — عامل الخدمة: إشعارات + تشغيل الواجهة دون إنترنت
const CACHE = 'owner-chat-v10';
const SHELL = ['./', 'index.html', 'config.js', 'app.js', 'app.css', 'manifest.webmanifest', 'icon-180.png', 'icon-192.png', 'icon-512.png'];

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys()
      .then((ks) => Promise.all(ks.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

// الواجهة: من الشبكة أولاً (لتصل التحديثات)، ومن النسخة المحفوظة إن لم يوجد إنترنت.
self.addEventListener('fetch', (e) => {
  const u = new URL(e.request.url);
  if (e.request.method !== 'GET' || u.origin !== location.origin || u.pathname.startsWith('/api/') || u.pathname === '/ws') return;
  e.respondWith(
    fetch(e.request)
      .then((r) => {
        if (r.ok) {
          const copy = r.clone();
          caches.open(CACHE).then((c) => c.put(e.request.mode === 'navigate' ? 'index.html' : e.request, copy));
        }
        return r;
      })
      .catch(async () => (await caches.match(e.request.mode === 'navigate' ? 'index.html' : e.request, { ignoreSearch: true })) || Response.error()),
  );
});

self.addEventListener('push', (e) => {
  // يجب أن يُعرض إشعار في كل الأحوال: آبل تلغي الاشتراك إن وصل إشعار دون أن يُعرض شيء.
  let d = {};
  try {
    d = e.data ? e.data.json() : {};
  } catch {
    d = { title: 'رسائل المالك', body: e.data ? e.data.text() : '' };
  }
  // الصيغة التصريحية (web_push: 8030): iOS 18.4+ يعرضها وحده إن لم نعرض بديلاً؛ هنا نعرضها
  // بأنفسنا ليعمل الشيء نفسه على iOS الأقدم وأندرويد.
  const n = d.web_push === 8030 && d.notification ? d.notification : d;
  const chat = d.chat || null;
  e.waitUntil(
    self.registration.showNotification(n.title || 'رسائل المالك', {
      body: n.body || 'وصلتك رسالة جديدة',
      tag: n.tag || chat || 'owner-chat',
      renotify: true,
      icon: 'icon-192.png',
      badge: 'icon-192.png',
      data: { chat, url: n.navigate || null },
      lang: 'ar',
      dir: 'rtl',
    }),
  );
});

self.addEventListener('notificationclick', (e) => {
  e.notification.close();
  const chat = e.notification.data?.chat;
  e.waitUntil(
    (async () => {
      const all = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
      const c = all[0];
      if (c) {
        await c.focus();
        if (chat) c.postMessage({ open: chat });
        return;
      }
      await self.clients.openWindow(e.notification.data?.url || (chat ? `./?chat=${encodeURIComponent(chat)}` : './'));
    })(),
  );
});
