/* Youth Worship Console service worker: offline app shell cache (relative to the SW scope so GitHub Pages subpaths work). */
'use strict';

const CACHE_PREFIX = 'ywc-';
const CACHE_NAME = 'ywc-shell-v1';
const SHELL_FILES = [
  './',
  './index.html',
  './intro-engine.js',
  './key-detector.js',
  './setlist-store.js',
  './manifest.webmanifest',
  './manifest.json'
];

const SCOPE_URL = new URL(self.registration ? self.registration.scope : './', self.location.href);
const SHELL_URLS = SHELL_FILES.map(file => new URL(file, SCOPE_URL).href);
const INDEX_URL = new URL('./index.html', SCOPE_URL).href;
const ROOT_URL = new URL('./', SCOPE_URL).href;

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then(cache => cache.addAll(SHELL_URLS))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then(keys => Promise.all(
        keys
          .filter(key => key.startsWith(CACHE_PREFIX) && key !== CACHE_NAME)
          .map(key => caches.delete(key))
      ))
      .then(() => self.clients.claim())
  );
});

function isSameOrigin(url) {
  try {
    return new URL(url, self.location.href).origin === self.location.origin;
  } catch (err) {
    return false;
  }
}

function isDocumentRequest(request) {
  if (request.mode === 'navigate') return true;
  if (request.destination === 'document') return true;
  const accept = request.headers && request.headers.get ? (request.headers.get('accept') || '') : '';
  return accept.includes('text/html');
}

async function handleDocument(request, event) {
  const cache = await caches.open(CACHE_NAME);
  try {
    const fresh = await fetch(request);
    if (fresh && fresh.ok) {
      // Keep both the directory URL and index.html aliases in sync, otherwise an offline visit to `./`
      // (the manifest start_url) would serve the installation-time HTML after an HTML-only deploy.
      const update = Promise.all([
        cache.put(INDEX_URL, fresh.clone()).catch(() => {}),
        cache.put(ROOT_URL, fresh.clone()).catch(() => {})
      ]).then(() => undefined);
      if (event && typeof event.waitUntil === 'function') event.waitUntil(update);
    }
    return fresh;
  } catch (err) {
    const cached = (await cache.match(request)) || (await cache.match(INDEX_URL)) || (await cache.match(ROOT_URL));
    if (cached) return cached;
    return new Response('오프라인 상태이며 저장된 앱 셸이 없습니다.', {
      status: 503,
      headers: { 'Content-Type': 'text/plain; charset=utf-8' }
    });
  }
}

async function handleAsset(request, event) {
  const cache = await caches.open(CACHE_NAME);
  const cached = await cache.match(request, { ignoreSearch: false });
  const networkUpdate = fetch(request)
    .then((response) => {
      if (response && response.ok) {
        return cache.put(request, response.clone()).then(() => response).catch(() => response);
      }
      return response;
    })
    .catch(() => null);

  if (cached) {
    // Stale-while-revalidate: answer from cache immediately and keep the worker alive to refresh it.
    if (event && typeof event.waitUntil === 'function') event.waitUntil(networkUpdate.then(() => undefined));
    return cached;
  }
  const fresh = await networkUpdate;
  if (fresh) return fresh;
  return new Response('', { status: 504, statusText: 'Offline' });
}

self.addEventListener('fetch', (event) => {
  const request = event.request;
  if (!request || request.method !== 'GET') return;
  if (!isSameOrigin(request.url)) return;

  if (isDocumentRequest(request)) {
    event.respondWith(handleDocument(request, event));
    return;
  }
  event.respondWith(handleAsset(request, event));
});
