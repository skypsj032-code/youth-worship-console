'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const SetlistStore = require('./setlist-store.js');
const { MemoryAdapter } = SetlistStore;

function builtin(title, overrides = {}) {
  return SetlistStore.createItem({
    title,
    source: 'builtin',
    presetId: 'amazing-grace',
    settings: { baseKey: 'G', bpm: 72 },
    ...overrides
  });
}

test('normalizeSettings fills defaults and clamps invalid values', () => {
  assert.deepEqual(SetlistStore.normalizeSettings(undefined), { ...SetlistStore.DEFAULT_SETTINGS });

  const s = SetlistStore.normalizeSettings({
    transposeSemis: 99,
    baseKey: 'H',
    keyBaseOverride: 'nope',
    bpm: 10,
    dynamicsLevel: 7,
    melodyGuide: 'yes',
    introEnabled: false,
    countInEnabled: 0,
    introPreset: 'weird',
    introStartBar: 5,
    introEndBar: 2,
    loopEnabled: true,
    loopStartBar: 9,
    loopEndBar: 3
  });
  assert.equal(s.transposeSemis, 11);
  assert.equal(s.baseKey, 'C');
  assert.equal(s.keyBaseOverride, null);
  assert.equal(s.bpm, 45);
  assert.equal(s.dynamicsLevel, 3);
  assert.equal(s.melodyGuide, true);
  assert.equal(s.introEnabled, false);
  assert.equal(s.countInEnabled, true);
  assert.equal(s.introPreset, '4');
  assert.equal(s.introStartBar, 5);
  assert.equal(s.introEndBar, 5);
  assert.equal(s.loopEnabled, true);
  assert.equal(s.loopStartBar, 9);
  assert.equal(s.loopEndBar, 9);
  // Uploaded MIDI supports up to 180 BPM in parseStandardMidi, so stored settings must keep that range.
  assert.equal(SetlistStore.normalizeSettings({ bpm: 172 }).bpm, 172);
  assert.equal(SetlistStore.normalizeSettings({ bpm: 999 }).bpm, 180);
  // Key-up reservation can push transpose above the manual +6 cap (up to +11); keep that range.
  assert.equal(SetlistStore.normalizeSettings({ transposeSemis: 7 }).transposeSemis, 7);
  assert.equal(SetlistStore.normalizeSettings({ transposeSemis: 11 }).transposeSemis, 11);
  assert.equal(SetlistStore.normalizeSettings({ transposeSemis: 12 }).transposeSemis, 11);
  assert.equal(SetlistStore.normalizeSettings({ transposeSemis: -99 }).transposeSemis, -6);
});

test('setlist CRUD: save, list, get, rename, delete', async () => {
  const store = new SetlistStore({ adapter: new MemoryAdapter() });
  await store.init();
  assert.equal(store.persistent, true);

  const created = await store.saveSetlist({ name: '  주일 오전  ', items: [] });
  assert.ok(created.id);
  assert.equal(created.name, '주일 오전');
  assert.deepEqual(created.items, []);
  assert.ok(created.createdAt > 0);
  assert.ok(created.updatedAt >= created.createdAt);

  let list = await store.listSetlists();
  assert.equal(list.length, 1);
  assert.equal(list[0].id, created.id);

  const updated = await store.saveSetlist({ ...created, name: '주일 2부', items: [builtin('첫 곡')] });
  assert.equal(updated.id, created.id);
  assert.equal(updated.createdAt, created.createdAt);
  assert.ok(updated.updatedAt >= created.updatedAt);

  const got = await store.getSetlist(created.id);
  assert.equal(got.name, '주일 2부');
  assert.equal(got.items.length, 1);
  assert.equal(got.items[0].title, '첫 곡');

  const unnamed = await store.saveSetlist({ name: '   ', items: [] });
  assert.equal(unnamed.name, '오늘 찬양 셋리스트');

  await store.deleteSetlist(created.id);
  assert.equal(await store.getSetlist(created.id), null);
  list = await store.listSetlists();
  assert.deepEqual(list.map(r => r.id), [unnamed.id]);
  assert.equal(await store.getSetlist('missing-id'), null);
});

test('per-song settings and uploaded MIDI ArrayBuffer survive save and restore', async () => {
  const store = new SetlistStore({ adapter: new MemoryAdapter() });
  await store.init();

  const bytes = new Uint8Array([0x4d, 0x54, 0x68, 0x64, 0, 0, 0, 6, 1, 2, 3, 4, 5, 6]);
  const settings = {
    transposeSemis: -3,
    baseKey: 'D',
    keyBaseOverride: 'E',
    bpm: 88,
    dynamicsLevel: 3,
    melodyGuide: false,
    introEnabled: false,
    countInEnabled: false,
    introPreset: 'custom',
    introStartBar: 5,
    introEndBar: 8,
    loopEnabled: true,
    loopStartBar: 9,
    loopEndBar: 16
  };
  const uploaded = SetlistStore.createItem({
    title: 'd-major-test',
    source: 'midi',
    fileName: 'd-major-test.mid',
    midiBuffer: bytes.buffer,
    settings
  });
  assert.equal(uploaded.source, 'midi');
  assert.equal(uploaded.presetId, null);

  const record = await store.saveSetlist({ name: '업로드 포함', items: [uploaded, builtin('내장 곡')] });
  const restored = await store.getSetlist(record.id);
  const first = restored.items[0];
  assert.equal(first.title, 'd-major-test');
  assert.equal(first.source, 'midi');
  assert.equal(first.fileName, 'd-major-test.mid');
  assert.deepEqual({ ...first.settings }, settings);
  assert.ok(first.midiBuffer instanceof ArrayBuffer);
  assert.deepEqual([...new Uint8Array(first.midiBuffer)], [...bytes]);

  const second = restored.items[1];
  assert.equal(second.source, 'builtin');
  assert.equal(second.presetId, 'amazing-grace');
  assert.equal(second.midiBuffer, null);
  assert.equal(second.settings.baseKey, 'G');
  assert.equal(second.settings.bpm, 72);
});

test('moveItem pure helper and store.moveItem reorder and persist', async () => {
  const items = ['A', 'B', 'C'].map(title => builtin(title));
  assert.deepEqual(SetlistStore.moveItem(items, 1, -1).map(x => x.title), ['B', 'A', 'C']);
  assert.deepEqual(SetlistStore.moveItem(items, 0, 1).map(x => x.title), ['B', 'A', 'C']);
  assert.deepEqual(SetlistStore.moveItem(items, 2, 1).map(x => x.title), ['A', 'B', 'C']);
  assert.deepEqual(SetlistStore.moveItem(items, 0, -1).map(x => x.title), ['A', 'B', 'C']);
  assert.deepEqual(items.map(x => x.title), ['A', 'B', 'C'], 'input array is not mutated');

  const store = new SetlistStore({ adapter: new MemoryAdapter() });
  await store.init();
  let record = await store.saveSetlist({ name: '순서 테스트', items });

  record = await store.moveItem(record.id, 2, -1);
  assert.deepEqual(record.items.map(x => x.title), ['A', 'C', 'B']);
  record = await store.moveItem(record.id, 0, 1);
  assert.deepEqual(record.items.map(x => x.title), ['C', 'A', 'B']);
  record = await store.moveItem(record.id, 0, -1);
  assert.deepEqual(record.items.map(x => x.title), ['C', 'A', 'B']);
  record = await store.moveItem(record.id, 2, 1);
  assert.deepEqual(record.items.map(x => x.title), ['C', 'A', 'B']);

  const reloaded = await store.getSetlist(record.id);
  assert.deepEqual(reloaded.items.map(x => x.title), ['C', 'A', 'B']);
  assert.equal(await store.moveItem('missing-id', 0, 1), null);
});

test('restore across store instances: list, active setlist and active index', async () => {
  const adapter = new MemoryAdapter();
  const first = new SetlistStore({ adapter });
  await first.init();
  const recA = await first.saveSetlist({ name: '1부', items: [builtin('A'), builtin('B')] });
  const recB = await first.saveSetlist({ name: '2부', items: [builtin('C')] });
  await first.setActiveState({ activeSetlistId: recA.id, activeIndex: 1 });

  const second = new SetlistStore({ adapter });
  await second.init();
  const list = await second.listSetlists();
  assert.deepEqual(list.map(r => r.name), ['1부', '2부']);

  const state = await second.getActiveState();
  assert.deepEqual(state, { activeSetlistId: recA.id, activeIndex: 1 });
  const restored = await second.getSetlist(state.activeSetlistId);
  assert.deepEqual(restored.items.map(x => x.title), ['A', 'B']);
  assert.equal(restored.items[state.activeIndex].title, 'B');

  restored.items[0].title = '변경됨';
  restored.items[0].settings.bpm = 1;
  const again = await second.getSetlist(recA.id);
  assert.equal(again.items[0].title, 'A');
  assert.equal(again.items[0].settings.bpm, 72);

  await second.setActiveState({ activeSetlistId: recB.id, activeIndex: -4 });
  assert.deepEqual(await second.getActiveState(), { activeSetlistId: recB.id, activeIndex: 0 });
  await second.setActiveState({});
  assert.deepEqual(await second.getActiveState(), { activeSetlistId: null, activeIndex: 0 });

  await second.deleteSetlist(recA.id);
  assert.equal(await second.getSetlist(recA.id), null);
  assert.deepEqual((await second.listSetlists()).map(r => r.id), [recB.id]);
});

test('saveSetlist snapshots the record before awaiting the adapter', async () => {
  class SlowAdapter extends MemoryAdapter {
    async get(storeName, key) {
      await new Promise(resolve => setTimeout(resolve, 20));
      return super.get(storeName, key);
    }
  }
  const store = new SetlistStore({ adapter: new SlowAdapter() });
  await store.init();
  const rec = await store.saveSetlist({ name: '원본', items: [builtin('A')] });
  const editing = { ...rec, name: '수정', items: [...rec.items, builtin('B')] };
  const pending = store.saveSetlist(editing);
  editing.name = '저장 후 변경';
  editing.items.push(builtin('C'));
  const saved = await pending;
  assert.equal(saved.name, '수정');
  assert.deepEqual(saved.items.map(x => x.title), ['A', 'B']);
  const reloaded = await store.getSetlist(rec.id);
  assert.equal(reloaded.name, '수정');
  assert.deepEqual(reloaded.items.map(x => x.title), ['A', 'B']);
});

test('falls back to in-memory storage when IndexedDB is unavailable or fails to open', async () => {
  const warnings = [];
  const store = new SetlistStore({
    idbFactory: null,
    onFallback: (warning) => warnings.push(warning)
  });
  await store.init();
  assert.equal(store.persistent, false);
  assert.equal(warnings.length, 1);
  assert.match(store.warning, /IndexedDB/);

  const rec = await store.saveSetlist({ name: '임시', items: [builtin('T')] });
  assert.ok(rec.id);
  assert.equal((await store.listSetlists()).length, 1);
  await store.setActiveState({ activeSetlistId: rec.id, activeIndex: 0 });
  assert.deepEqual(await store.getActiveState(), { activeSetlistId: rec.id, activeIndex: 0 });
  assert.deepEqual(await store.moveItem(rec.id, 0, 0).then(r => r.items.map(x => x.title)), ['T']);

  const brokenFactory = { open() { throw new Error('denied'); } };
  let fallbackCount = 0;
  const second = new SetlistStore({
    idbFactory: brokenFactory,
    onFallback: () => { fallbackCount++; }
  });
  await second.init();
  assert.equal(second.persistent, false);
  assert.equal(fallbackCount, 1);
  assert.ok(second.openError instanceof Error);
  await second.saveSetlist({ name: '폴백', items: [] });
  assert.equal((await second.listSetlists()).length, 1);
});
