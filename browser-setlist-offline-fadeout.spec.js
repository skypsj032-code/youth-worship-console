const { test, expect } = require('@playwright/test');
test.setTimeout(60000);

const BASE = 'http://127.0.0.1:8000/';
const AMAZING = '나 같은 죄인 살리신 (16마디 정식 편곡)';
const HOW_GREAT = '주 하나님 지으신 모든 세계 (16마디 편곡)';

function collectErrors(page) {
  const errors = [];
  page.on('pageerror', e => errors.push('PAGEERROR: ' + e.message));
  page.on('console', m => { if (m.type() === 'error') errors.push('CONSOLE: ' + m.text()); });
  return errors;
}

async function openApp(page) {
  await page.goto(BASE);
  await page.waitForFunction(() => typeof Tone !== 'undefined' && document.querySelectorAll('.bar-cell').length === 16 && window.setlistReady === true, null, { timeout: 25000 });
}

async function reloadRestored(page) {
  await page.reload();
  await page.waitForFunction(() => typeof Tone !== 'undefined' && document.querySelectorAll('.bar-cell').length > 0 && window.setlistReady === true, null, { timeout: 25000 });
}

// Minimal Standard MIDI File writer (format 1, 480 ticks per beat) for upload tests.
function vlq(value) { const bytes = [value & 0x7f]; let v = value >>> 7; while (v > 0) { bytes.unshift((v & 0x7f) | 0x80); v >>>= 7; } return bytes; }
function midiFile(tracks, ticksPerBeat = 480) {
  const header = Buffer.alloc(14);
  header.write('MThd', 0, 'ascii');
  header.writeUInt32BE(6, 4);
  header.writeUInt16BE(1, 8);
  header.writeUInt16BE(tracks.length, 10);
  header.writeUInt16BE(ticksPerBeat, 12);
  const chunks = tracks.map(events => {
    const sorted = events.slice().sort((a, b) => a.tick - b.tick || a.order - b.order);
    const bytes = []; let last = 0;
    for (const ev of sorted) { bytes.push(...vlq(ev.tick - last), ...ev.bytes); last = ev.tick; }
    bytes.push(0x00, 0xff, 0x2f, 0x00);
    const head = Buffer.alloc(8);
    head.write('MTrk', 0, 'ascii');
    head.writeUInt32BE(bytes.length, 4);
    return Buffer.concat([head, Buffer.from(bytes)]);
  });
  return Buffer.concat([header, ...chunks]);
}
function noteEvents(notes, channel = 0) {
  const events = [];
  for (const note of notes) {
    events.push({ tick: note.tick, order: 1, bytes: [0x90 | channel, note.midi, note.velocity || 100] });
    events.push({ tick: note.tick + (note.duration || 480), order: 0, bytes: [0x80 | channel, note.midi, 0] });
  }
  return events;
}

test('setlist: add songs → reload restore → reorder → next/prev switch → remove → delete', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  // Song 1 with custom settings: transpose +1, BPM 74, intro 1~2, loop 9~16
  await page.fill('#setlistNameInput', '주일 오전 찬양');
  await page.click('#keyUpBtn');
  await page.click('#bpmUpBtn');
  await page.selectOption('#introPresetSelect', '2');
  await page.selectOption('#loopRangeSelect', '9-16');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await expect(page.locator('#setlistPosition')).toHaveText('1 / 1곡');
  await expect(page.locator('#setlistSelect option:checked')).toContainText('주일 오전 찬양');

  // Song 2 with different settings: transpose +2, BPM 72, intro last 4 bars
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#keyUpBtn');
  await page.click('#keyUpBtn');
  await page.click('#bpmDownBtn');
  await page.selectOption('#introPresetSelect', 'last4');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(2);
  await expect(page.locator('#setlistPosition')).toHaveText('2 / 2곡');
  await page.click('#setlistSaveBtn');

  // Reload: everything comes back from IndexedDB, including the active song and its settings
  await reloadRestored(page);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(2);
  await expect(page.locator('#setlistItems .setlist-item').nth(0).locator('[data-action="load"]')).toHaveText(AMAZING);
  await expect(page.locator('#setlistItems .setlist-item').nth(1).locator('[data-action="load"]')).toHaveText(HOW_GREAT);
  await expect(page.locator('#setlistNameInput')).toHaveValue('주일 오전 찬양');
  await expect(page.locator('#setlistPosition')).toHaveText('2 / 2곡');
  await expect(page.locator('#songTitleLabel')).toHaveText(HOW_GREAT);
  await expect(page.locator('#keyDisplay')).toHaveText('D (+2)');
  await expect(page.locator('#bpmDisplay')).toHaveText('72');
  await expect(page.locator('#introPresetSelect')).toHaveValue('last4');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 13~16마디 (4마디)');
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 OFF');

  const stored = await page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    const list = await s.listSetlists();
    const state = await s.getActiveState();
    return {
      count: list.length,
      name: list[0].name,
      items: list[0].items.map(i => ({ title: i.title, source: i.source, presetId: i.presetId, settings: i.settings })),
      state
    };
  });
  expect(stored.count).toBe(1);
  expect(stored.name).toBe('주일 오전 찬양');
  expect(stored.items[0]).toMatchObject({ title: AMAZING, source: 'builtin', presetId: 'amazing-grace' });
  expect(stored.items[0].settings).toMatchObject({ transposeSemis: 1, baseKey: 'G', bpm: 74, introPreset: '2', introStartBar: 1, introEndBar: 2, loopEnabled: true, loopStartBar: 9, loopEndBar: 16 });
  expect(stored.items[1].settings).toMatchObject({ transposeSemis: 2, baseKey: 'C', bpm: 72, introPreset: 'last4', introStartBar: 13, introEndBar: 16, loopEnabled: false });
  expect(stored.state.activeIndex).toBe(1);

  // Reorder: move the active second song up
  await page.locator('#setlistItems .setlist-item[data-index="1"] [data-action="up"]').click();
  await expect(page.locator('#setlistItems .setlist-item').nth(0).locator('[data-action="load"]')).toHaveText(HOW_GREAT);
  await expect(page.locator('#setlistItems .setlist-item').nth(1).locator('[data-action="load"]')).toHaveText(AMAZING);
  await expect(page.locator('#setlistPosition')).toHaveText('1 / 2곡');
  await expect(page.locator('#songTitleLabel')).toHaveText(HOW_GREAT);
  await expect.poll(() => page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    const list = await s.listSetlists();
    return list[0].items.map(i => i.title);
  }), { timeout: 5000 }).toEqual([HOW_GREAT, AMAZING]);

  await reloadRestored(page);
  await expect(page.locator('#setlistItems .setlist-item').nth(0).locator('[data-action="load"]')).toHaveText(HOW_GREAT);
  await expect(page.locator('#setlistItems .setlist-item').nth(1).locator('[data-action="load"]')).toHaveText(AMAZING);
  await expect(page.locator('#setlistPosition')).toHaveText('1 / 2곡');

  // One-touch next song applies that song's saved settings
  await page.click('#setlistNextBtn');
  await expect(page.locator('#setlistPosition')).toHaveText('2 / 2곡');
  await expect(page.locator('#setlistNowTitle')).toHaveText(AMAZING);
  await expect(page.locator('#songTitleLabel')).toHaveText(AMAZING);
  await expect(page.locator('#keyDisplay')).toHaveText('Ab (+1)');
  await expect(page.locator('#bpmDisplay')).toHaveText('74');
  await expect(page.locator('#introPresetSelect')).toHaveValue('2');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 1~2마디 (2마디)');
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (9~16)');
  await expect(page.locator('#loopStartBarInput')).toHaveValue('9');
  await expect(page.locator('#loopEndBarInput')).toHaveValue('16');
  await expect(page.locator('#setlistNextBtn')).toBeDisabled();

  // Previous song goes back with its own settings
  await page.click('#setlistPrevBtn');
  await expect(page.locator('#setlistPosition')).toHaveText('1 / 2곡');
  await expect(page.locator('#songTitleLabel')).toHaveText(HOW_GREAT);
  await expect(page.locator('#keyDisplay')).toHaveText('D (+2)');
  await expect(page.locator('#introPresetSelect')).toHaveValue('last4');
  await expect(page.locator('#setlistPrevBtn')).toBeDisabled();

  // Remove a single item
  await page.locator('#setlistItems .setlist-item[data-index="1"] [data-action="remove"]').click();
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await expect(page.locator('#setlistPosition')).toHaveText('1 / 1곡');
  await expect(page.locator('#songTitleLabel')).toHaveText(HOW_GREAT);

  // Delete the setlist (two-step confirm) and verify it stays deleted after reload
  await page.click('#setlistDeleteBtn');
  await expect(page.locator('#setlistDeleteBtnText')).toHaveText('한 번 더 누르면 삭제');
  await page.click('#setlistDeleteBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(0);
  await expect(page.locator('#setlistPosition')).toHaveText('0 / 0곡');
  await expect(page.locator('#setlistSelect option:checked')).toHaveText('저장된 셋리스트 없음');
  await expect.poll(() => page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    return (await s.listSetlists()).length;
  }), { timeout: 5000 }).toBe(0);

  await reloadRestored(page);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(0);
  await expect(page.locator('#setlistSelect option:checked')).toHaveText('저장된 셋리스트 없음');
  const afterDelete = await page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    return (await s.listSetlists()).length;
  });
  expect(afterDelete).toBe(0);
  expect(errors).toEqual([]);
});

test('multiple setlists: new, save with name, load another setlist, rename', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  // Setlist A with the default song
  await page.fill('#setlistNameInput', '1부 찬양');
  await page.click('#setlistAddCurrentBtn');
  await page.click('#setlistSaveBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);

  // Start a fresh setlist B with another song
  await page.click('#setlistNewBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(0);
  await expect(page.locator('#setlistNameInput')).toHaveValue('');
  await page.fill('#setlistNameInput', '2부 찬양');
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await page.click('#setlistSaveBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await expect(page.locator('#songTitleLabel')).toHaveText(HOW_GREAT);

  const options = await page.locator('#setlistSelect option').allTextContents();
  expect(options).toEqual(expect.arrayContaining(['1부 찬양 (1곡)', '2부 찬양 (1곡)']));

  // Load setlist A from the select: its song and settings are applied
  const idA = await page.evaluate(() => setlistRecords.find(r => r.name === '1부 찬양').id);
  await page.selectOption('#setlistSelect', idA);
  await expect(page.locator('#setlistNameInput')).toHaveValue('1부 찬양');
  await expect(page.locator('#songTitleLabel')).toHaveText(AMAZING);
  await expect(page.locator('#setlistNowTitle')).toHaveText(AMAZING);
  await expect(page.locator('#setlistPosition')).toHaveText('1 / 1곡');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);

  // Rename and save
  await page.fill('#setlistNameInput', '1부 찬양 (수정)');
  await page.click('#setlistSaveBtn');
  await expect(page.locator('#setlistSelect option:checked')).toContainText('1부 찬양 (수정) (1곡)');

  await reloadRestored(page);
  await expect(page.locator('#setlistSelect option')).toHaveCount(2);
  await expect(page.locator('#setlistSelect option:checked')).toContainText('1부 찬양 (수정) (1곡)');
  await expect(page.locator('#songTitleLabel')).toHaveText(AMAZING);
  expect(errors).toEqual([]);
});

test('uploaded MIDI is kept in the setlist (ArrayBuffer + meta + settings) and restored after reload', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  const melody = [{ tick: 0, midi: 50, duration: 480 }, { tick: 0, midi: 57, duration: 480 }, { tick: 480, midi: 62, duration: 480 }, { tick: 960, midi: 66, duration: 480 }, { tick: 1440, midi: 69, duration: 480 }, { tick: 1920, midi: 74, duration: 960 }];
  const drums = [{ tick: 0, midi: 60, duration: 240 }, { tick: 480, midi: 64, duration: 240 }];
  // 172 BPM (supported by parseStandardMidi up to 180) must survive setlist save/restore unclamped.
  const tempoUs = Math.round(60000000 / 172);
  const tempoEvent = { tick: 0, order: -1, bytes: [0xff, 0x51, 0x03, (tempoUs >> 16) & 0xff, (tempoUs >> 8) & 0xff, tempoUs & 0xff] };
  const buffer = midiFile([[...noteEvents(melody, 0), tempoEvent], noteEvents(drums, 9)]);

  await page.setInputFiles('#midiFileInput', { name: 'd-major-test.mid', mimeType: 'audio/midi', buffer });
  await expect(page.locator('#songTitleLabel')).toHaveText('d-major-test');
  await expect(page.locator('#keyDisplay')).toHaveText('D (0)');
  await expect(page.locator('#bpmDisplay')).toHaveText('172');
  await expect(page.locator('#keyBaseControl')).toBeVisible();

  await page.click('#keyUpBtn');
  await page.selectOption('#introPresetSelect', '2');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await expect(page.locator('#setlistItems .setlist-item').nth(0).locator('[data-action="load"]')).toHaveText('d-major-test');
  await expect(page.locator('#setlistNameInput')).toHaveValue('오늘 찬양 셋리스트');

  const stored = await page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    const list = await s.listSetlists();
    const item = list[0].items[0];
    return {
      source: item.source,
      fileName: item.fileName,
      byteLength: item.midiBuffer && item.midiBuffer.byteLength,
      settings: item.settings
    };
  });
  expect(stored.source).toBe('midi');
  expect(stored.fileName).toBe('d-major-test.mid');
  expect(stored.byteLength).toBe(buffer.length);
  expect(stored.settings).toMatchObject({ baseKey: 'D', transposeSemis: 1, bpm: 172, introPreset: '2', introStartBar: 1, introEndBar: 2 });

  await reloadRestored(page);
  await expect(page.locator('#songTitleLabel')).toHaveText('d-major-test');
  await expect(page.locator('#keyDisplay')).toHaveText('Eb (+1)');
  await expect(page.locator('#bpmDisplay')).toHaveText('172');
  await expect(page.locator('#keyBaseControl')).toBeVisible();
  await expect(page.locator('#keyBaseSelect')).toHaveValue('D');
  await expect(page.locator('#introPresetSelect')).toHaveValue('2');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 1~2마디 (2마디)');
  await expect(page.locator('#setlistPosition')).toHaveText('1 / 1곡');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);

  const restored = await page.evaluate(() => ({
    tracks: currentSong.tracks.length,
    notes: currentSong.tracks[0].notes.length,
    baseKey: currentSong.baseKey,
    source: currentSong.keySource,
    presetId: currentPresetId,
    hasBuffer: !!currentMidiBuffer
  }));
  expect(restored).toEqual({ tracks: 1, notes: 6, baseKey: 'D', source: 'detected', presetId: null, hasBuffer: true });
  expect(errors).toEqual([]);
});

test('service worker registers, precaches the app shell and serves it while offline', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  const sw = await page.evaluate(async () => {
    const reg = await Promise.race([
      navigator.serviceWorker.ready,
      new Promise((_, reject) => setTimeout(() => reject(new Error('service worker ready timeout')), 15000))
    ]);
    return {
      scope: reg.scope,
      active: !!reg.active,
      scriptURL: reg.active ? reg.active.scriptURL : ''
    };
  });
  expect(sw.active).toBe(true);
  expect(sw.scriptURL).toBe(BASE + 'sw.js');
  expect(sw.scope).toBe(BASE);

  await expect.poll(async () => page.evaluate(async () => {
    const keys = await caches.keys();
    if (!keys.includes('ywc-shell-v1')) return false;
    const cache = await caches.open('ywc-shell-v1');
    const paths = (await cache.keys()).map(r => new URL(r.url).pathname);
    return ['/', '/index.html', '/intro-engine.js', '/key-detector.js', '/setlist-store.js', '/manifest.webmanifest'].every(p => paths.includes(p));
  }), { timeout: 10000 }).toBe(true);

  // The pinned runtime scripts (Tone.js, Lucide, Tailwind) are precached for a real offline startup.
  const runtimeUrls = [
    'https://cdn.tailwindcss.com/3.4.17',
    'https://unpkg.com/lucide@0.460.0/dist/umd/lucide.min.js',
    'https://cdn.jsdelivr.net/npm/tone@14.8.49/build/Tone.js'
  ];
  await expect.poll(async () => page.evaluate(async (urls) => {
    const keys = await caches.keys();
    if (!keys.includes('ywc-runtime-v1')) return false;
    const cache = await caches.open('ywc-runtime-v1');
    const list = (await cache.keys()).map(r => r.url);
    return urls.every(u => list.includes(u));
  }, runtimeUrls), { timeout: 15000 }).toBe(true);

  await expect(page.locator('link[rel="manifest"]')).toHaveAttribute('href', './manifest.webmanifest');
  const manifest = await page.evaluate(async () => (await fetch('./manifest.webmanifest')).json());
  expect(manifest).toMatchObject({ name: 'LogosWorship (로고스 워십)', short_name: 'LogosWorship', start_url: './', display: 'standalone', lang: 'ko' });
  expect(JSON.stringify(manifest)).not.toMatch(/https?:\/\//);

  await page.waitForFunction(() => !!navigator.serviceWorker.controller, null, { timeout: 5000 });

  // An online navigation must refresh both cached document aliases (`./` and `index.html`),
  // so an offline visit to `./` never falls back to installation-time HTML.
  await page.evaluate(async () => {
    const cache = await caches.open('ywc-shell-v1');
    const stale = '<!doctype html><title>stale-shell</title>';
    const headers = { 'Content-Type': 'text/html; charset=utf-8' };
    await cache.put(new URL('./', location.href).href, new Response(stale, { headers }));
    await cache.put(new URL('./index.html', location.href).href, new Response(stale, { headers }));
  });
  await page.reload();
  await page.waitForFunction(() => typeof Tone !== 'undefined' && window.setlistReady === true, null, { timeout: 20000 });
  await expect.poll(async () => page.evaluate(async () => {
    const cache = await caches.open('ywc-shell-v1');
    const root = await cache.match(new URL('./', location.href).href);
    const index = await cache.match(new URL('./index.html', location.href).href);
    if (!root || !index) return false;
    const [rootText, indexText] = await Promise.all([root.text(), index.text()]);
    return rootText.includes('setlistPanel') && indexText.includes('setlistPanel') && !rootText.includes('stale-shell');
  }), { timeout: 10000 }).toBe(true);
  await page.waitForFunction(() => !!navigator.serviceWorker.controller, null, { timeout: 5000 });

  // Save a setlist so the offline page can prove the whole app restored from IndexedDB.
  await page.fill('#setlistNameInput', '오프라인 테스트');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);

  // Drop the ordinary HTTP cache so the offline page must rely on the service worker caches alone.
  const cdp = await page.context().newCDPSession(page);
  await cdp.send('Network.clearBrowserCache');
  await cdp.detach().catch(() => {});

  // Go offline: cached same-origin shell files must still be served by the service worker
  await page.context().setOffline(true);
  try {
    const offline = await page.evaluate(async () => {
      const out = {};
      for (const p of ['./index.html', './intro-engine.js', './key-detector.js', './setlist-store.js', './manifest.webmanifest']) {
        try {
          const r = await fetch(p, { cache: 'no-store' });
          const text = await r.text();
          out[p] = { ok: r.ok, status: r.status, length: text.length };
        } catch (e) {
          out[p] = { error: String(e) };
        }
      }
      return out;
    });
    for (const p of ['./index.html', './intro-engine.js', './key-detector.js', './setlist-store.js', './manifest.webmanifest']) {
      expect(offline[p].ok).toBe(true);
      expect(offline[p].status).toBe(200);
      expect(offline[p].length).toBeGreaterThan(20);
    }

    // A navigation request while offline falls back to the cached document and starts the full app
    // using the cached runtime scripts, then restores the saved setlist from IndexedDB.
    const page2 = await page.context().newPage();
    try {
      const resp = await page2.goto(BASE, { waitUntil: 'domcontentloaded', timeout: 15000 });
      expect(resp).not.toBeNull();
      expect(await resp.fromServiceWorker()).toBe(true);
      expect(await page2.title()).toBe('LogosWorship (로고스 워십) — 라이브 찬양 반주 콘솔');
      await page2.waitForFunction(() => typeof Tone !== 'undefined' && window.setlistReady === true && document.querySelectorAll('.bar-cell').length === 16, null, { timeout: 15000 });
      await expect(page2.locator('#setlistPanel')).toHaveCount(1);
      await expect(page2.locator('#padKeepFadeBtn')).toHaveCount(1);
      await expect(page2.locator('#setlistItems .setlist-item')).toHaveCount(1);
      await expect(page2.locator('#setlistItems .setlist-item [data-action="load"]')).toHaveText(AMAZING);
      await expect(page2.locator('#setlistNowTitle')).toHaveText(AMAZING);
      expect(await page2.evaluate(() => ({
        tone: typeof Tone !== 'undefined',
        engineReady: engine.ready,
        current: currentSong.title,
        tiles: document.querySelectorAll('.bar-cell').length,
        persistent: !!(setlistStore && setlistStore.persistent)
      }))).toEqual({ tone: true, engineReady: true, current: AMAZING, tiles: 16, persistent: true });
    } finally {
      await page2.close();
    }
  } finally {
    await page.context().setOffline(false);
  }
  expect(errors).toEqual([]);
});

test('pad-sustaining fade-out: piano fades and stops while the pad keeps sounding, then piano gain restores on replay', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  await expect(page.locator('#fadeOutDurationSelect')).toHaveValue('3');
  await expect(page.locator('#padKeepFadeBtnText')).toHaveText('멘트 전환 (패드 유지)');

  await page.click('#worshipPadBtn');
  await expect.poll(() => page.evaluate(() => engine.padActive)).toBe(true);
  await expect(page.locator('#padStatusBadge')).toHaveText('ON · G');

  await page.click('#playPauseBtn');
  await expect.poll(() => page.evaluate(() => isPlaying && Tone.Transport.state === 'started')).toBe(true);
  await expect.poll(() => page.evaluate(() => engine.padGain.gain.value), { timeout: 4000 }).toBeGreaterThan(0.2);
  const before = await page.evaluate(() => ({ piano: engine.pianoGain.gain.value, pad: engine.padGain.gain.value }));
  expect(before.piano).toBeGreaterThan(0.95);
  expect(before.pad).toBeGreaterThan(0.2);

  await page.selectOption('#fadeOutDurationSelect', '2');
  await page.click('#padKeepFadeBtn');

  // Piano gain is ramping down while the pad stays active
  await expect.poll(() => page.evaluate(() => engine.pianoGain.gain.value), { timeout: 4000 }).toBeLessThan(0.9);
  const mid = await page.evaluate(() => ({ padActive: engine.padActive, pad: engine.padGain.gain.value }));
  expect(mid.padActive).toBe(true);
  expect(mid.pad).toBeGreaterThan(0.15);

  // Fade completes: transport pauses, piano is silent, pad still on
  await expect.poll(() => page.evaluate(() => !isPlaying && Tone.Transport.state === 'paused' && engine.pianoGain.gain.value <= 0.02), { timeout: 6000 }).toBe(true);
  const afterFade = await page.evaluate(() => ({
    piano: engine.pianoGain.gain.value,
    padActive: engine.padActive,
    pad: engine.padGain.gain.value,
    padNotes: engine.padNotes.length,
    badge: document.getElementById('padStatusBadge').textContent,
    playText: document.getElementById('playPauseText').textContent
  }));
  expect(afterFade.piano).toBeLessThanOrEqual(0.02);
  expect(afterFade.padActive).toBe(true);
  expect(afterFade.pad).toBeGreaterThan(0.2);
  expect(afterFade.padNotes).toBe(5);
  expect(afterFade.badge).toContain('ON');
  expect(afterFade.playText).toBe('반주 시작');

  // Next play restores piano gain immediately (never stuck at 0)
  await page.click('#playPauseBtn');
  await expect.poll(() => page.evaluate(() => isPlaying && Tone.Transport.state === 'started' && engine.pianoGain.gain.value > 0.97), { timeout: 4000 }).toBe(true);
  await page.waitForTimeout(500);
  const afterReplay = await page.evaluate(() => ({ piano: engine.pianoGain.gain.value, padActive: engine.padActive, pad: engine.padGain.gain.value }));
  expect(afterReplay.piano).toBeGreaterThan(0.97);
  expect(afterReplay.padActive).toBe(true);
  expect(afterReplay.pad).toBeGreaterThan(0.2);

  // Pad can still be switched off on its own without touching the piano gain
  await page.click('#worshipPadBtn');
  await expect.poll(() => page.evaluate(() => engine.padActive)).toBe(false);
  await expect(page.locator('#padStatusBadge')).toHaveText('OFF');
  expect(await page.evaluate(() => engine.pianoGain.gain.value)).toBeGreaterThan(0.97);
  expect(errors).toEqual([]);
});

test('switching to a new setlist while a save is pending does not restore the old setlist', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  await page.fill('#setlistNameInput', '원래 셋리스트');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  const originalId = await page.evaluate(() => activeSetlist.id);

  // Hold the next IndexedDB save until we explicitly release it
  await page.evaluate(() => {
    const original = setlistStore.saveSetlist.bind(setlistStore);
    window.__releasePendingSave = null;
    setlistStore.saveSetlist = (record) => new Promise((resolve, reject) => {
      window.__releasePendingSave = () => original(record).then(resolve, reject);
    });
  });

  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await expect.poll(() => page.evaluate(() => typeof window.__releasePendingSave === 'function')).toBe(true);

  // While the save is still pending, switch to a fresh setlist
  await page.click('#setlistNewBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(0);
  expect(await page.evaluate(() => activeSetlist)).toBeNull();

  // Release the old save: it must not overwrite the fresh selection or its active state
  await page.evaluate(() => { const release = window.__releasePendingSave; window.__releasePendingSave = null; release(); });
  await expect.poll(() => page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    const list = await s.listSetlists();
    return list.length === 1 && list[0].items.length === 2;
  }), { timeout: 5000 }).toBe(true);
  await page.waitForTimeout(200);
  expect(await page.evaluate(() => ({ active: activeSetlist, position: document.getElementById('setlistPosition').textContent }))).toEqual({ active: null, position: '0 / 0곡' });
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(0);
  await expect(page.locator('#setlistNameInput')).toHaveValue('');
  expect((await page.evaluate(async () => { const s = new SetlistStore(); await s.init(); return s.getActiveState(); })).activeSetlistId).toBeNull();

  const stored = await page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    const list = await s.listSetlists();
    return { id: list[0].id, name: list[0].name, items: list[0].items.length };
  });
  expect(stored).toEqual({ id: originalId, name: '원래 셋리스트', items: 2 });
  await expect(page.locator('#setlistSelect option')).toHaveCount(1);
  await expect(page.locator('#setlistSelect option').first()).toContainText('원래 셋리스트 (2곡)');
  expect(errors).toEqual([]);
});

test('overlapping edits keep newer items when an earlier save completes', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  await page.fill('#setlistNameInput', '겹친 편집');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);

  await page.evaluate(() => {
    const original = setlistStore.saveSetlist.bind(setlistStore);
    window.__pendingSaves = [];
    setlistStore.saveSetlist = (record) => new Promise((resolve, reject) => {
      window.__pendingSaves.push(() => original(record).then(resolve, reject));
    });
    window.__releaseNextSave = () => {
      const release = window.__pendingSaves.shift();
      if (release) release();
      return !!release;
    };
  });

  // B: save becomes pending
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await expect.poll(() => page.evaluate(() => window.__pendingSaves.length)).toBe(1);

  // C: added while B is still pending (queued behind B)
  await page.selectOption('#presetSelect', 'amazing-grace');
  await page.click('#setlistAddCurrentBtn');
  await expect.poll(() => page.evaluate(() => activeSetlist.items.length)).toBe(3);

  // B completes while C is queued: the older A/B save must not replace in-memory A/B/C
  await page.evaluate(() => window.__releaseNextSave());
  await expect.poll(() => page.evaluate(() => window.__pendingSaves.length)).toBe(1);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(3);
  expect(await page.evaluate(() => activeSetlist.items.map(i => i.title))).toEqual([AMAZING, HOW_GREAT, AMAZING]);

  // D added before C finishes: must build on A/B/C, never on the older A/B snapshot
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await expect.poll(() => page.evaluate(() => activeSetlist.items.length)).toBe(4);

  await page.evaluate(() => window.__releaseNextSave());
  await expect.poll(() => page.evaluate(() => window.__pendingSaves.length)).toBe(1);
  await page.evaluate(() => window.__releaseNextSave());
  await expect.poll(() => page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    const list = await s.listSetlists();
    return list.length === 1 && list[0].items.length === 4;
  }), { timeout: 5000 }).toBe(true);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(4);
  expect(await page.evaluate(() => activeSetlist.items.map(i => i.title))).toEqual([AMAZING, HOW_GREAT, AMAZING, HOW_GREAT]);

  await reloadRestored(page);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(4);
  expect(await page.evaluate(() => activeSetlist.items.map(i => i.title))).toEqual([AMAZING, HOW_GREAT, AMAZING, HOW_GREAT]);
  expect(errors).toEqual([]);
});

test('confirming delete while a save is pending leaves the setlist deleted', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  await page.fill('#setlistNameInput', '삭제 될 셋리스트');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);

  await page.evaluate(() => {
    const original = setlistStore.saveSetlist.bind(setlistStore);
    window.__pendingSaves = [];
    setlistStore.saveSetlist = (record) => new Promise((resolve, reject) => {
      window.__pendingSaves.push(() => original(record).then(resolve, reject));
    });
    window.__releaseNextSave = () => {
      const release = window.__pendingSaves.shift();
      if (release) release();
      return !!release;
    };
  });

  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await expect.poll(() => page.evaluate(() => window.__pendingSaves.length)).toBe(1);

  await page.click('#setlistDeleteBtn');
  await page.click('#setlistDeleteBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(0);
  await expect(page.locator('#setlistSelect option:checked')).toHaveText('저장된 셋리스트 없음');

  // Release the pending save: the delete is serialized after it and must still remove the record.
  await page.evaluate(() => window.__releaseNextSave());
  await expect.poll(() => page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    return (await s.listSetlists()).length;
  }), { timeout: 5000 }).toBe(0);
  await expect(page.locator('#setlistSelect option:checked')).toHaveText('저장된 셋리스트 없음');

  await reloadRestored(page);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(0);
  await expect(page.locator('#setlistSelect option:checked')).toHaveText('저장된 셋리스트 없음');
  expect(await page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    return (await s.listSetlists()).length;
  })).toBe(0);
  expect(errors).toEqual([]);
});

test('key-up reachable transpose (+7) is preserved in setlist save and restore', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  // A queued half-step key-up from +6 lands on +7 (manual buttons stop at +6).
  await page.evaluate(() => { transposeSemis = 7; updateKeyUI(); });
  await expect(page.locator('#keyDisplay')).toHaveText('D (+7)');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  const stored = await page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    const list = await s.listSetlists();
    return list[0].items[0].settings.transposeSemis;
  });
  expect(stored).toBe(7);

  await reloadRestored(page);
  await expect(page.locator('#keyDisplay')).toHaveText('D (+7)');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  expect(await page.evaluate(() => transposeSemis)).toBe(7);
  expect(errors).toEqual([]);
});

test('switching away and back to a setlist during a pending save keeps its newest edits', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  // Setlist A (one song) and setlist B (one song)
  await page.fill('#setlistNameInput', '목록 A');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await page.click('#setlistNewBtn');
  await page.fill('#setlistNameInput', '목록 B');
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await expect(page.locator('#setlistSelect option')).toHaveCount(2);
  const ids = await page.evaluate(() => Object.fromEntries(setlistRecords.map(r => [r.name, r.id])));

  await page.selectOption('#setlistSelect', ids['목록 A']);
  await expect(page.locator('#songTitleLabel')).toHaveText(AMAZING);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);

  await page.evaluate(() => {
    const original = setlistStore.saveSetlist.bind(setlistStore);
    window.__pendingSaves = [];
    setlistStore.saveSetlist = (record) => new Promise((resolve, reject) => {
      window.__pendingSaves.push(() => original(record).then(resolve, reject));
    });
    window.__releaseNextSave = () => {
      const release = window.__pendingSaves.shift();
      if (release) release();
      return !!release;
    };
  });

  // Add a second song to A while its save is delayed
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await expect.poll(() => page.evaluate(() => window.__pendingSaves.length)).toBe(1);
  expect(await page.evaluate(() => activeSetlist.items.length)).toBe(2);

  // Switch to B and back to A while A's save is still pending
  await page.selectOption('#setlistSelect', ids['목록 B']);
  await page.selectOption('#setlistSelect', ids['목록 A']);
  await page.evaluate(() => window.__releaseNextSave());

  await expect.poll(() => page.evaluate(() => ({
    id: activeSetlist && activeSetlist.id,
    len: activeSetlist && activeSetlist.items.length,
    title: activeSetlist && activeSetlist.items[activeSetlistIndex] && activeSetlist.items[activeSetlistIndex].title
  })), { timeout: 5000 }).toEqual({ id: ids['목록 A'], len: 2, title: HOW_GREAT });
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(2);
  await expect(page.locator('#setlistSelect')).toHaveValue(ids['목록 A']);

  // Adding a third song now must build on both existing songs (the second is never lost).
  await page.evaluate(() => { delete setlistStore.saveSetlist; });
  await page.selectOption('#presetSelect', 'amazing-grace');
  await page.click('#setlistAddCurrentBtn');
  await expect.poll(() => page.evaluate(async id => {
    const s = new SetlistStore();
    await s.init();
    const rec = await s.getSetlist(id);
    return rec ? rec.items.map(i => i.title) : null;
  }, ids['목록 A']), { timeout: 5000 }).toEqual([AMAZING, HOW_GREAT, AMAZING]);

  await reloadRestored(page);
  await expect(page.locator('#setlistSelect')).toHaveValue(ids['목록 A']);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(3);
  expect(errors).toEqual([]);
});

test('starting a new setlist while a pending selection waits on a save wins over that selection', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  await page.fill('#setlistNameInput', '목록 A');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await page.click('#setlistNewBtn');
  await page.fill('#setlistNameInput', '목록 B');
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  const ids = await page.evaluate(() => Object.fromEntries(setlistRecords.map(r => [r.name, r.id])));

  await page.selectOption('#setlistSelect', ids['목록 A']);
  await expect(page.locator('#songTitleLabel')).toHaveText(AMAZING);

  await page.evaluate(() => {
    const original = setlistStore.saveSetlist.bind(setlistStore);
    window.__pendingSaves = [];
    setlistStore.saveSetlist = (record) => new Promise((resolve, reject) => {
      window.__pendingSaves.push(() => original(record).then(resolve, reject));
    });
    window.__releaseNextSave = () => {
      const release = window.__pendingSaves.shift();
      if (release) release();
      return !!release;
    };
  });

  // Add a second song to A; its save is delayed.
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await expect.poll(() => page.evaluate(() => window.__pendingSaves.length)).toBe(1);

  // Pick B (waits on the pending save), then start a fresh setlist before it can finish.
  await page.selectOption('#setlistSelect', ids['목록 B']);
  await page.click('#setlistNewBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(0);
  await page.evaluate(() => window.__releaseNextSave());
  await page.waitForTimeout(400);

  // The pending B selection must not overwrite the fresh setlist.
  expect(await page.evaluate(() => ({ active: activeSetlist, position: document.getElementById('setlistPosition').textContent }))).toEqual({ active: null, position: '0 / 0곡' });
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(0);
  await expect(page.locator('#setlistNameInput')).toHaveValue('');
  await expect(page.locator('#setlistSelect')).toHaveValue('');

  // Adding a song now goes into a brand-new setlist, not into B.
  await page.evaluate(() => { delete setlistStore.saveSetlist; });
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  const added = await page.evaluate(() => ({ id: activeSetlist.id, name: activeSetlist.name, items: activeSetlist.items.length }));
  expect(added.id).not.toBe(ids['목록 B']);
  expect(added.id).not.toBe(ids['목록 A']);
  expect(added.name).toBe('오늘 찬양 셋리스트');
  expect(added.items).toBe(1);
  expect(await page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    return (await s.listSetlists()).length;
  })).toBe(3);
  expect(errors).toEqual([]);
});

test('rapid deletes while a save is pending remove the visible songs, not stale row indexes', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  await page.fill('#setlistNameInput', '빠른 삭제');
  await page.click('#setlistAddCurrentBtn');
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await page.selectOption('#presetSelect', 'amazing-grace');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(3);

  await page.evaluate(() => {
    const original = setlistStore.saveSetlist.bind(setlistStore);
    window.__pendingSaves = [];
    setlistStore.saveSetlist = (record) => new Promise((resolve, reject) => {
      window.__pendingSaves.push(() => original(record).then(resolve, reject));
    });
    window.__releaseNextSave = () => {
      const release = window.__pendingSaves.shift();
      if (release) release();
      return !!release;
    };
  });

  // Delete A (row 0) while the save is delayed; the list must re-render immediately.
  await page.locator('#setlistItems .setlist-item[data-index="0"] [data-action="remove"]').click();
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(2);
  await expect(page.locator('#setlistItems .setlist-item').nth(0).locator('[data-action="load"]')).toHaveText(HOW_GREAT);
  await expect(page.locator('#setlistItems .setlist-item').nth(1).locator('[data-action="load"]')).toHaveText(AMAZING);
  await expect.poll(() => page.evaluate(() => window.__pendingSaves.length)).toBe(1);

  // Delete the visible B row right away, before the first save finished.
  await page.locator('#setlistItems .setlist-item', { hasText: HOW_GREAT }).locator('[data-action="remove"]').click();
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await expect(page.locator('#setlistItems .setlist-item [data-action="load"]')).toHaveText(AMAZING);
  expect(await page.evaluate(() => activeSetlist.items.map(i => i.title))).toEqual([AMAZING]);

  // Release the two queued saves; the surviving item must be C (AMAZING), never the deleted B.
  await page.evaluate(() => window.__releaseNextSave());
  await expect.poll(() => page.evaluate(() => window.__pendingSaves.length)).toBe(1);
  await page.evaluate(() => window.__releaseNextSave());
  await expect.poll(() => page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    const list = await s.listSetlists();
    return list.length === 1 && list[0].items.length === 1 ? list[0].items[0].title : 'pending';
  }), { timeout: 5000 }).toBe(AMAZING);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await expect(page.locator('#setlistItems .setlist-item [data-action="load"]')).toHaveText(AMAZING);

  await reloadRestored(page);
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(1);
  await expect(page.locator('#setlistItems .setlist-item [data-action="load"]')).toHaveText(AMAZING);
  expect(errors).toEqual([]);
});

test('deleting the active song loads its replacement immediately and never stops playback restarted during a pending save', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  await page.fill('#setlistNameInput', '활성 곡 삭제');
  await page.click('#setlistAddCurrentBtn');
  await page.selectOption('#presetSelect', 'how-great');
  await page.click('#setlistAddCurrentBtn');
  await page.selectOption('#presetSelect', 'amazing-grace');
  await page.click('#setlistAddCurrentBtn');
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(3);
  await expect(page.locator('#setlistPosition')).toHaveText('3 / 3곡');

  await page.evaluate(() => {
    const original = setlistStore.saveSetlist.bind(setlistStore);
    window.__pendingSaves = [];
    setlistStore.saveSetlist = (record) => new Promise((resolve, reject) => {
      window.__pendingSaves.push(() => original(record).then(resolve, reject));
    });
    window.__releaseNextSave = () => {
      const release = window.__pendingSaves.shift();
      if (release) release();
      return !!release;
    };
  });

  // Delete the active third song (C) while the save is delayed.
  await page.locator('#setlistItems .setlist-item[data-index="2"] [data-action="remove"]').click();
  await expect(page.locator('#setlistItems .setlist-item')).toHaveCount(2);
  await expect(page.locator('#setlistPosition')).toHaveText('2 / 2곡');
  await expect(page.locator('#songTitleLabel')).toHaveText(HOW_GREAT);
  await expect.poll(() => page.evaluate(() => window.__pendingSaves.length)).toBe(1);

  // While the deletion save is still pending, the user picks another song and starts playing.
  await page.locator('#setlistItems .setlist-item[data-index="0"] [data-action="load"]').click();
  await expect(page.locator('#songTitleLabel')).toHaveText(AMAZING);
  await expect(page.locator('#setlistPosition')).toHaveText('1 / 2곡');
  await page.click('#playPauseBtn');
  await expect.poll(() => page.evaluate(() => isPlaying && Tone.Transport.state === 'started')).toBe(true);
  await page.waitForTimeout(650);
  const ticksBefore = await page.evaluate(() => Tone.Transport.ticks);
  expect(ticksBefore).toBeGreaterThan(0);

  // The delayed save completing must not re-activate the replacement song or stop playback.
  await page.evaluate(() => window.__releaseNextSave());
  await expect.poll(() => page.evaluate(async () => {
    const s = new SetlistStore();
    await s.init();
    const list = await s.listSetlists();
    return list.length === 1 && list[0].items.length === 2;
  }), { timeout: 5000 }).toBe(true);
  await page.waitForTimeout(500);
  const afterSave = await page.evaluate(() => ({
    isPlaying,
    state: Tone.Transport.state,
    ticks: Tone.Transport.ticks,
    activeIndex: activeSetlistIndex,
    title: currentSong.title
  }));
  expect(afterSave.isPlaying).toBe(true);
  expect(afterSave.state).toBe('started');
  expect(afterSave.ticks).toBeGreaterThan(ticksBefore);
  expect(afterSave.activeIndex).toBe(0);
  expect(afterSave.title).toBe(AMAZING);
  expect(errors).toEqual([]);
});

test('pad-sustaining fade cancels a queued ending so the pad stays on through the fade', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  await page.uncheck('#countInEnabledCheck');
  await page.uncheck('#introEnabledCheck');
  await page.click('#worshipPadBtn');
  await expect.poll(() => page.evaluate(() => engine.padActive)).toBe(true);
  await expect.poll(() => page.evaluate(() => engine.padGain.gain.value), { timeout: 4000 }).toBeGreaterThan(0.2);
  await page.evaluate(() => {
    window.__ritards = 0;
    const original = engine.playRitardEnding.bind(engine);
    engine.playRitardEnding = (...args) => { window.__ritards += 1; return original(...args); };
  });

  await page.click('#playPauseBtn');
  await expect.poll(() => page.evaluate(() => isPlaying && Tone.Transport.state === 'started')).toBe(true);
  await page.waitForTimeout(400);
  await page.click('#cueEndingBtn');
  await expect.poll(() => page.evaluate(() => queuedEnding)).toBe(true);

  // Start the fade before the next bar boundary: the queued ending must be cancelled right away.
  await page.selectOption('#fadeOutDurationSelect', '3');
  await page.click('#padKeepFadeBtn');
  expect(await page.evaluate(() => ({ queuedEnding, queuedKeyUp }))).toEqual({ queuedEnding: false, queuedKeyUp: 0 });
  await expect(page.locator('#cueStatusBadge')).toHaveText('예약된 연출 없음');

  await expect.poll(() => page.evaluate(() => !isPlaying && Tone.Transport.state === 'paused' && engine.pianoGain.gain.value <= 0.02), { timeout: 6000 }).toBe(true);
  // Wait past the old ending's 3.2s pad-off timer: the pad must still be on.
  await page.waitForTimeout(3500);
  const after = await page.evaluate(() => ({
    padActive: engine.padActive,
    pad: engine.padGain.gain.value,
    badge: document.getElementById('padStatusBadge').textContent,
    ritards: window.__ritards,
    isPlaying,
    piano: engine.pianoGain.gain.value
  }));
  expect(after.padActive).toBe(true);
  expect(after.pad).toBeGreaterThan(0.2);
  expect(after.badge).toContain('ON');
  expect(after.ritards).toBe(0);
  expect(after.isPlaying).toBe(false);
  expect(after.piano).toBeLessThanOrEqual(0.02);
  expect(errors).toEqual([]);
});

test('cancelling a fade by pausing restores piano gain and a stale fade timer does not stop playback or mute it', async ({ page }) => {
  const errors = collectErrors(page);
  await openApp(page);

  await page.click('#worshipPadBtn');
  await expect.poll(() => page.evaluate(() => engine.padActive)).toBe(true);
  await page.click('#playPauseBtn');
  await expect.poll(() => page.evaluate(() => isPlaying)).toBe(true);
  await page.waitForTimeout(500);

  await page.selectOption('#fadeOutDurationSelect', '4');
  await page.click('#padKeepFadeBtn');
  await expect.poll(() => page.evaluate(() => engine.pianoGain.gain.value), { timeout: 3000 }).toBeLessThan(0.95);

  // User pauses during the fade: the pending fade is cancelled and the gain returns to full
  await page.click('#playPauseBtn');
  await expect.poll(() => page.evaluate(() => engine.pianoGain.gain.value), { timeout: 3000 }).toBeGreaterThan(0.97);
  expect(await page.evaluate(() => ({ state: Tone.Transport.state, isPlaying, padActive: engine.padActive }))).toEqual({ state: 'paused', isPlaying: false, padActive: true });

  // Wait past the original 4-second fade window: nothing else fires and the gain stays at 1
  await page.waitForTimeout(4300);
  const later = await page.evaluate(() => ({ gain: engine.pianoGain.gain.value, state: Tone.Transport.state, isPlaying, padActive: engine.padActive }));
  expect(later.gain).toBeGreaterThan(0.97);
  expect(later.state).toBe('paused');
  expect(later.isPlaying).toBe(false);
  expect(later.padActive).toBe(true);

  await page.click('#playPauseBtn');
  await expect.poll(() => page.evaluate(() => isPlaying && Tone.Transport.state === 'started' && engine.pianoGain.gain.value > 0.97), { timeout: 4000 }).toBe(true);
  expect(errors).toEqual([]);
});
