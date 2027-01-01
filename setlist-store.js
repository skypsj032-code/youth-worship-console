/* Worship setlist storage (IndexedDB with injectable / in-memory adapter fallback, pure JS UMD). */
(function (root) {
  'use strict';

  const DB_NAME = 'ywc-setlists';
  const DB_VERSION = 1;
  const STORES = Object.freeze({ setlists: 'setlists', state: 'state' });
  const ACTIVE_STATE_KEY = 'active';
  const UNAVAILABLE_WARNING = 'IndexedDB를 사용할 수 없어 이 탭에서만 임시로 유지됩니다. 새로고침하면 저장한 셋리스트가 사라집니다.';

  const DEFAULT_SETTINGS = Object.freeze({
    transposeSemis: 0,
    baseKey: 'C',
    keyBaseOverride: null,
    bpm: 72,
    dynamicsLevel: 2,
    melodyGuide: true,
    introEnabled: true,
    countInEnabled: true,
    introPreset: '4',
    introStartBar: 1,
    introEndBar: 4,
    loopEnabled: false,
    loopStartBar: 1,
    loopEndBar: 4
  });

  const KEY_PATTERN = /^(C|D|E|F|G|A|B)(b|#)?$/;
  let lastIssuedTimestamp = 0;

  // Monotonic timestamp so records created in the same millisecond still keep a stable order.
  function nextTimestamp() {
    const now = Date.now();
    lastIssuedTimestamp = now > lastIssuedTimestamp ? now : lastIssuedTimestamp + 1;
    return lastIssuedTimestamp;
  }

  function generateId(prefix) {
    const head = prefix || 'id';
    try {
      if (typeof crypto !== 'undefined' && crypto && typeof crypto.randomUUID === 'function') {
        return `${head}-${crypto.randomUUID()}`;
      }
    } catch (err) { /* fall through to the random fallback */ }
    return `${head}-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
  }

  function cloneValue(value) {
    if (value === null || typeof value !== 'object') return value;
    if (typeof ArrayBuffer !== 'undefined' && value instanceof ArrayBuffer) return value.slice(0);
    if (typeof ArrayBuffer !== 'undefined' && ArrayBuffer.isView(value)) {
      return new value.constructor(value.buffer.slice(value.byteOffset, value.byteOffset + value.byteLength));
    }
    if (Array.isArray(value)) return value.map(cloneValue);
    const out = {};
    for (const key of Object.keys(value)) out[key] = cloneValue(value[key]);
    return out;
  }

  function toArrayBuffer(value) {
    if (!value) return null;
    if (typeof ArrayBuffer !== 'undefined' && value instanceof ArrayBuffer) return value.slice(0);
    if (typeof ArrayBuffer !== 'undefined' && ArrayBuffer.isView(value)) {
      return value.buffer.slice(value.byteOffset, value.byteOffset + value.byteLength);
    }
    if (value && value.type === 'Buffer' && Array.isArray(value.data)) return new Uint8Array(value.data).buffer;
    return null;
  }

  function toIntInRange(value, fallback, min, max) {
    const n = Math.round(Number(value));
    if (!Number.isFinite(n)) return fallback;
    return Math.min(max, Math.max(min, n));
  }

  function toBool(value, fallback) {
    return typeof value === 'boolean' ? value : fallback;
  }

  function normalizeSettings(input) {
    const s = input && typeof input === 'object' ? input : {};
    const baseKey = typeof s.baseKey === 'string' && KEY_PATTERN.test(s.baseKey) ? s.baseKey : DEFAULT_SETTINGS.baseKey;
    const keyBaseOverride = typeof s.keyBaseOverride === 'string' && KEY_PATTERN.test(s.keyBaseOverride) ? s.keyBaseOverride : null;
    const introPreset = ['2', '4', '8', 'last4', 'custom'].includes(String(s.introPreset)) ? String(s.introPreset) : DEFAULT_SETTINGS.introPreset;
    const introStartBar = toIntInRange(s.introStartBar, DEFAULT_SETTINGS.introStartBar, 1, 999);
    const introEndBar = Math.max(introStartBar, toIntInRange(s.introEndBar, DEFAULT_SETTINGS.introEndBar, 1, 999));
    const loopStartBar = toIntInRange(s.loopStartBar, DEFAULT_SETTINGS.loopStartBar, 1, 999);
    const loopEndBar = Math.max(loopStartBar, toIntInRange(s.loopEndBar, DEFAULT_SETTINGS.loopEndBar, 1, 999));
    return {
      transposeSemis: toIntInRange(s.transposeSemis, DEFAULT_SETTINGS.transposeSemis, -6, 11),
      baseKey,
      keyBaseOverride,
      bpm: toIntInRange(s.bpm, DEFAULT_SETTINGS.bpm, 45, 180),
      dynamicsLevel: toIntInRange(s.dynamicsLevel, DEFAULT_SETTINGS.dynamicsLevel, 1, 3),
      melodyGuide: toBool(s.melodyGuide, DEFAULT_SETTINGS.melodyGuide),
      introEnabled: toBool(s.introEnabled, DEFAULT_SETTINGS.introEnabled),
      countInEnabled: toBool(s.countInEnabled, DEFAULT_SETTINGS.countInEnabled),
      introPreset,
      introStartBar,
      introEndBar,
      loopEnabled: toBool(s.loopEnabled, DEFAULT_SETTINGS.loopEnabled),
      loopStartBar,
      loopEndBar
    };
  }

  function normalizeItem(input) {
    const it = input && typeof input === 'object' ? input : {};
    const source = ['builtin', 'midi', 'inline'].includes(it.source)
      ? it.source
      : (it.presetId ? 'builtin' : (it.midiBuffer ? 'midi' : 'inline'));
    const title = typeof it.title === 'string' && it.title.trim() ? it.title.trim() : '제목 없는 곡';
    return {
      id: typeof it.id === 'string' && it.id ? it.id : generateId('item'),
      title,
      source,
      presetId: typeof it.presetId === 'string' && it.presetId ? it.presetId : null,
      fileName: typeof it.fileName === 'string' && it.fileName ? it.fileName : null,
      midiBuffer: source === 'midi' ? toArrayBuffer(it.midiBuffer) : null,
      songData: source === 'inline' && it.songData && typeof it.songData === 'object' ? cloneValue(it.songData) : null,
      settings: normalizeSettings(it.settings)
    };
  }

  function createItem(input) {
    return normalizeItem(input);
  }

  function normalizeSetlist(record) {
    const r = record && typeof record === 'object' ? record : {};
    const createdAt = Number.isFinite(Number(r.createdAt)) ? Number(r.createdAt) : nextTimestamp();
    const updatedAt = Number.isFinite(Number(r.updatedAt)) ? Number(r.updatedAt) : createdAt;
    return {
      id: typeof r.id === 'string' && r.id ? r.id : generateId('setlist'),
      name: typeof r.name === 'string' && r.name.trim() ? r.name.trim() : '오늘 찬양 셋리스트',
      items: Array.isArray(r.items) ? r.items.map(normalizeItem) : [],
      createdAt,
      updatedAt
    };
  }

  function createSetlist(name, items) {
    const now = nextTimestamp();
    return normalizeSetlist({ name, items: Array.isArray(items) ? items : [], createdAt: now, updatedAt: now });
  }

  // Move an item by delta (-1 up, +1 down). Returns a new array; out-of-range moves return a copy unchanged.
  function moveItem(items, index, delta) {
    const arr = Array.isArray(items) ? items.slice() : [];
    const from = Number(index);
    const step = Number(delta);
    const to = from + step;
    if (!Number.isInteger(from) || !Number.isInteger(step) || from < 0 || from >= arr.length || to < 0 || to >= arr.length || step === 0) {
      return arr;
    }
    const [moved] = arr.splice(from, 1);
    arr.splice(to, 0, moved);
    return arr;
  }

  // In-memory adapter with the same interface as the IndexedDB adapter (used by unit tests and as the fallback).
  class MemoryAdapter {
    constructor(initial) {
      this.stores = { setlists: new Map(), state: new Map() };
      if (initial && typeof initial === 'object') {
        for (const storeName of Object.keys(this.stores)) {
          const seed = initial[storeName];
          if (!seed) continue;
          if (Array.isArray(seed)) {
            for (const value of seed) this._putSync(storeName, value);
          } else if (typeof seed === 'object') {
            for (const key of Object.keys(seed)) this._putSync(storeName, seed[key]);
          }
        }
      }
    }
    _map(storeName) {
      if (!this.stores[storeName]) this.stores[storeName] = new Map();
      return this.stores[storeName];
    }
    _putSync(storeName, value) {
      const copy = cloneValue(value);
      const key = storeName === STORES.state ? copy.key : copy.id;
      this._map(storeName).set(key, copy);
      return key;
    }
    async getAll(storeName) {
      return [...this._map(storeName).values()].map(cloneValue);
    }
    async get(storeName, key) {
      const value = this._map(storeName).get(key);
      return value === undefined ? undefined : cloneValue(value);
    }
    async put(storeName, value) {
      return this._putSync(storeName, value);
    }
    async delete(storeName, key) {
      this._map(storeName).delete(key);
    }
    close() {}
  }

  class IndexedDbAdapter {
    constructor(idbFactory, dbName, version, storeNames) {
      this.idbFactory = idbFactory;
      this.dbName = dbName;
      this.version = version;
      this.storeNames = storeNames.slice();
      this.db = null;
    }
    open() {
      return new Promise((resolve, reject) => {
        let request;
        try {
          request = this.idbFactory.open(this.dbName, this.version);
        } catch (err) {
          reject(err);
          return;
        }
        request.onupgradeneeded = () => {
          const db = request.result;
          for (const name of this.storeNames) {
            if (!db.objectStoreNames.contains(name)) {
              db.createObjectStore(name, { keyPath: name === STORES.state ? 'key' : 'id' });
            }
          }
        };
        request.onsuccess = () => {
          this.db = request.result;
          resolve(this);
        };
        request.onerror = () => reject(request.error || new Error('IndexedDB open failed'));
        request.onblocked = () => reject(new Error('IndexedDB open blocked'));
      });
    }
    _request(mode, storeName, run) {
      return new Promise((resolve, reject) => {
        let tx;
        try {
          tx = this.db.transaction(storeName, mode);
        } catch (err) {
          reject(err);
          return;
        }
        let request;
        let result;
        try {
          request = run(tx.objectStore(storeName));
        } catch (err) {
          reject(err);
          return;
        }
        request.onsuccess = () => { result = request.result; };
        request.onerror = () => reject(request.error || new Error('IndexedDB request failed'));
        tx.oncomplete = () => resolve(result);
        tx.onerror = () => reject(tx.error || request.error || new Error('IndexedDB transaction failed'));
        tx.onabort = () => reject(tx.error || new Error('IndexedDB transaction aborted'));
      });
    }
    getAll(storeName) { return this._request('readonly', storeName, os => os.getAll()); }
    get(storeName, key) { return this._request('readonly', storeName, os => os.get(key)); }
    put(storeName, value) { return this._request('readwrite', storeName, os => os.put(value)); }
    delete(storeName, key) { return this._request('readwrite', storeName, os => os.delete(key)); }
    close() {
      if (this.db) {
        try { this.db.close(); } catch (err) { /* ignore */ }
        this.db = null;
      }
    }
  }

  class SetlistStore {
    constructor(options) {
      const opts = options && typeof options === 'object' ? options : {};
      this.dbName = opts.dbName || DB_NAME;
      this.version = opts.version || DB_VERSION;
      this.storeNames = Object.values(STORES);
      this.adapter = opts.adapter || null;
      this._forceTransient = opts.persistent === false;
      this.persistent = !!this.adapter && !this._forceTransient;
      this.idbFactory = opts.idbFactory !== undefined
        ? opts.idbFactory
        : (typeof indexedDB !== 'undefined' ? indexedDB : null);
      this.onFallback = typeof opts.onFallback === 'function' ? opts.onFallback : null;
      this.warning = '';
      this.openError = null;
      this._initPromise = null;
    }

    init() {
      if (!this._initPromise) this._initPromise = this._initialize();
      return this._initPromise.then(() => this);
    }

    async _initialize() {
      if (this.adapter) {
        this.persistent = !this._forceTransient;
        return;
      }
      if (this.idbFactory) {
        try {
          const adapter = new IndexedDbAdapter(this.idbFactory, this.dbName, this.version, this.storeNames);
          await adapter.open();
          this.adapter = adapter;
          this.persistent = !this._forceTransient;
          return;
        } catch (err) {
          this.openError = err;
        }
      }
      this.adapter = new MemoryAdapter();
      this.persistent = false;
      this.warning = UNAVAILABLE_WARNING;
      if (this.onFallback) {
        try { this.onFallback(this.warning, this.openError); } catch (err) { /* ignore listener errors */ }
      }
    }

    async _ensure() {
      if (!this.adapter) await this.init();
    }

    async listSetlists() {
      await this._ensure();
      const records = await this.adapter.getAll(STORES.setlists);
      return (records || []).map(normalizeSetlist).sort((a, b) => a.createdAt - b.createdAt || String(a.id).localeCompare(String(b.id)));
    }

    async getSetlist(id) {
      await this._ensure();
      if (!id) return null;
      const record = await this.adapter.get(STORES.setlists, id);
      return record ? normalizeSetlist(record) : null;
    }

    async saveSetlist(record) {
      const input = record && typeof record === 'object' ? record : {};
      // Snapshot before the first await so later edits to the caller's object cannot leak into this save.
      const base = normalizeSetlist(input);
      await this._ensure();
      let existing = null;
      if (input.id) {
        try { existing = await this.adapter.get(STORES.setlists, input.id); } catch (err) { existing = null; }
      }
      const now = nextTimestamp();
      const normalized = normalizeSetlist({
        ...base,
        id: input.id || base.id,
        createdAt: existing && existing.createdAt ? existing.createdAt : (input.createdAt || base.createdAt),
        updatedAt: now
      });
      await this.adapter.put(STORES.setlists, normalized);
      return normalizeSetlist(normalized);
    }

    async deleteSetlist(id) {
      await this._ensure();
      if (!id) return;
      await this.adapter.delete(STORES.setlists, id);
    }

    async moveItem(setlistId, index, delta) {
      await this._ensure();
      const record = await this.getSetlist(setlistId);
      if (!record) return null;
      const from = Number(index);
      const to = from + Number(delta);
      if (!Number.isInteger(from) || !Number.isInteger(Number(delta)) || from < 0 || from >= record.items.length || to < 0 || to >= record.items.length || Number(delta) === 0) {
        return record;
      }
      record.items = moveItem(record.items, from, Number(delta));
      return this.saveSetlist(record);
    }

    async getActiveState() {
      await this._ensure();
      const state = await this.adapter.get(STORES.state, ACTIVE_STATE_KEY);
      if (!state) return null;
      return {
        activeSetlistId: typeof state.activeSetlistId === 'string' && state.activeSetlistId ? state.activeSetlistId : null,
        activeIndex: Math.max(0, toIntInRange(state.activeIndex, 0, 0, 9999))
      };
    }

    async setActiveState(state) {
      await this._ensure();
      const input = state && typeof state === 'object' ? state : {};
      const record = {
        key: ACTIVE_STATE_KEY,
        activeSetlistId: typeof input.activeSetlistId === 'string' && input.activeSetlistId ? input.activeSetlistId : null,
        activeIndex: Math.max(0, toIntInRange(input.activeIndex, 0, 0, 9999)),
        updatedAt: Date.now()
      };
      await this.adapter.put(STORES.state, record);
      return { activeSetlistId: record.activeSetlistId, activeIndex: record.activeIndex };
    }

    close() {
      if (this.adapter && typeof this.adapter.close === 'function') this.adapter.close();
    }
  }

  SetlistStore.DB_NAME = DB_NAME;
  SetlistStore.DB_VERSION = DB_VERSION;
  SetlistStore.STORES = STORES;
  SetlistStore.UNAVAILABLE_WARNING = UNAVAILABLE_WARNING;
  SetlistStore.DEFAULT_SETTINGS = DEFAULT_SETTINGS;
  SetlistStore.generateId = generateId;
  SetlistStore.normalizeSettings = normalizeSettings;
  SetlistStore.normalizeItem = normalizeItem;
  SetlistStore.normalizeSetlist = normalizeSetlist;
  SetlistStore.createItem = createItem;
  SetlistStore.createSetlist = createSetlist;
  SetlistStore.moveItem = moveItem;
  SetlistStore.MemoryAdapter = MemoryAdapter;
  SetlistStore.IndexedDbAdapter = IndexedDbAdapter;

  if (typeof module !== 'undefined' && module.exports) module.exports = SetlistStore;
  if (root) root.SetlistStore = SetlistStore;
})(typeof globalThis !== 'undefined' ? globalThis : this);
