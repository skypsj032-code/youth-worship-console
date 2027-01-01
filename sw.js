/* Youth Worship Console service worker: offline app shell + pinned runtime cache.
 * All shell URLs are relative to the SW scope so GitHub Pages subpaths (/youth-worship-console/) work. */
'use strict';

const CACHE_PREFIX = 'ywc-';
const CACHE_NAME = 'ywc-shell-v1';
const RUNTIME_CACHE_NAME = 'ywc-runtime-v1';
const SHELL_FILES = [
  './',
  './index.html',
  './intro-engine.js',
  './key-detector.js',
  './setlist-store.js',
  './manifest.webmanifest',
  './manifest.json'
];
// Version-pinned third-party scripts the page needs to start when offline (cached in a separate runtime cache).
const RUNTIME_URLS = [
  'https://cdn.tailwindcss.com/3.4.17',
  'https://unpkg.com/lucide@0.460.0/dist/umd/lucide.min.js',
  'https://cdn.jsdelivr.net/npm/tone@14.8.49/build/Tone.js'
];
const RUNTIME_HOSTS = new Set(['cdn.tailwindcss.com', 'unpkg.com', 'cdn.jsdelivr.net']);
const RUNTIME_FETCH_TIMEOUT_MS = 6000;

const SCOPE_URL = new URL(self.registration ? self.registration.scope : './', self.location.href);
const SHELL_URLS = SHELL_FILES.map(file => new URL(file, SCOPE_URL).href);
const INDEX_URL = new URL('./index.html', SCOPE_URL).href;
const ROOT_URL = new URL('./', SCOPE_URL).href;

async function preloadRuntimeAssets() {
  const cache = await caches.open(RUNTIME_CACHE_NAME);
  await Promise.allSettled(RUNTIME_URLS.map(async (url) => {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), RUNTIME_FETCH_TIMEOUT_MS);
    try {
      // no-cors because cdn.tailwindcss.com sends no CORS headers; the opaque response is still cacheable.
      const response = await fetch(url, { mode: 'no-cors', credentials: 'omit', cache: 'no-store', signal: controller.signal });
      if (response && (response.ok || response.type === 'opaque')) {
        await cache.put(url, response.clone());
      }
    } catch (err) {
      // Best-effort: a runtime URL missed at install will be cached on its first controlled fetch.
    } finally {
      clearTimeout(timer);
    }
  }));
}

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then(cache => cache.addAll(SHELL_URLS))
      .then(() => preloadRuntimeAssets())
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then(keys => Promise.all(
        keys
          .filter(key => key.startsWith(CACHE_PREFIX) && key !== CACHE_NAME && key !== RUNTIME_CACHE_NAME)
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

function isRuntimeAsset(request) {
  try {
    const url = new URL(request.url);
    return (url.protocol === 'https:' || url.protocol === 'http:') && RUNTIME_HOSTS.has(url.hostname);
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

async function handleRuntimeAsset(request, event) {
  const cache = await caches.open(RUNTIME_CACHE_NAME);
  const cached = await cache.match(request);
  if (cached) return cached;
  try {
    const response = await fetch(request);
    if (response && (response.ok || response.type === 'opaque')) {
      const put = cache.put(request, response.clone()).catch(() => {});
      if (event && typeof event.waitUntil === 'function') event.waitUntil(put);
    }
    return response;
  } catch (err) {
    return new Response('', { status: 504, statusText: 'Offline runtime asset' });
  }
}

self.addEventListener('fetch', (event) => {
  const request = event.request;
  if (!request || request.method !== 'GET') return;
  if (!isSameOrigin(request.url)) {
    if (isRuntimeAsset(request)) event.respondWith(handleRuntimeAsset(request, event));
    return;
  }

  if (isDocumentRequest(request)) {
    event.respondWith(handleDocument(request, event));
    return;
  }
  event.respondWith(handleAsset(request, event));
});
