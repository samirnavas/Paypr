// The release build supplies the static asset allowlist and content hashes.
const cacheName = `paypr-shell-${version}`;

self.addEventListener('install', (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(cacheName);
    const files = Object.entries(resources);
    for (let i = 0; i < files.length; i += 12) {
      await cache.addAll(files.slice(i, i + 12).map(([url, integrity]) =>
        new Request(url, { integrity, cache: 'reload', credentials: 'same-origin' }),
      ));
    }
  })());
});

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const name of await caches.keys()) {
      if (name.startsWith('paypr-shell-') && name !== cacheName) {
        await caches.delete(name);
      }
    }
    await self.clients.claim();
  })());
});

self.addEventListener('fetch', (event) => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== self.location.origin ||
      request.headers.has('authorization') || request.headers.has('range')) {
    return;
  }

  const entry = request.mode === 'navigate' &&
      (url.pathname === '/' || url.pathname === '/auth/callback')
    ? '/index.html'
    : url.search === '' && Object.hasOwn(resources, url.pathname)
      ? url.pathname
      : null;
  if (!entry) return;

  event.respondWith((async () => {
    const cache = await caches.open(cacheName);
    const shellAsset = await cache.match(entry);
    if (shellAsset) return shellAsset;
    return fetch(new Request(entry, {
      integrity: resources[entry], credentials: 'same-origin', cache: 'no-store',
    }));
  })());
});
