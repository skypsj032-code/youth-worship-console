'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const K = require('./key-detector.js');

const html = fs.readFileSync(path.join(__dirname, 'index.html'), 'utf8');

const n = (midi, durationBeats = 1, extra = {}) => ({ midi, durationBeats, velocity: 0.8, ...extra });

function scaleNotes(root, mode, rootMidi = 60) {
  const steps = mode === 'major' ? [0, 2, 4, 5, 7, 9, 11, 12] : [0, 2, 3, 5, 7, 8, 10, 12];
  return steps.map(s => n(rootMidi + root + s, 1));
}

function transpose(notes, semis) {
  return notes.map(x => ({ ...x, midi: x.midi + semis }));
}

// ---- helpers to run pieces of index.html in Node without a browser ----

function extractSource(startMarker, endMarker) {
  const start = html.indexOf(startMarker);
  const end = html.indexOf(endMarker, start);
  assert.ok(start >= 0 && end > start, `markers not found: ${startMarker}`);
  return html.slice(start, end);
}

function loadBuiltInSongs() {
  const src = extractSource('function buildAmazingGrace16Bars()', '// 3. Tone.js Grand Piano');
  const ctx = {};
  vm.createContext(ctx);
  vm.runInContext(`${src}\nthis.songs = [buildAmazingGrace16Bars(), buildHowGreatThouArt16Bars()];`, ctx);
  return ctx.songs;
}

function loadMidiParser() {
  const src = extractSource('function parseStandardMidi(arrayBuffer)', '// 2. Built-In Authentic');
  return vm.runInNewContext(`(function(){ ${src}; return parseStandardMidi; })()`, { KeyDetector: K });
}

// Minimal Standard MIDI File writer for parser tests.
function vlq(value) {
  const bytes = [value & 0x7f];
  let v = value >>> 7;
  while (v > 0) {
    bytes.unshift((v & 0x7f) | 0x80);
    v >>>= 7;
  }
  return bytes;
}

function midiFile(trackEventLists, ticksPerBeat = 480) {
  const header = Buffer.alloc(14);
  header.write('MThd', 0, 'ascii');
  header.writeUInt32BE(6, 4);
  header.writeUInt16BE(1, 8); // format 1
  header.writeUInt16BE(trackEventLists.length, 10);
  header.writeUInt16BE(ticksPerBeat, 12);
  const chunks = trackEventLists.map(events => {
    const sorted = events.slice().sort((a, b) => a.tick - b.tick || a.order - b.order);
    const bytes = [];
    let last = 0;
    for (const ev of sorted) {
      bytes.push(...vlq(ev.tick - last), ...ev.bytes);
      last = ev.tick;
    }
    bytes.push(0x00, 0xff, 0x2f, 0x00); // end of track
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
    events.push({ tick: note.tick, order: 1, bytes: [0x90 | channel, note.midi, note.velocity ?? 100] });
    events.push({ tick: note.tick + (note.duration ?? 480), order: 0, bytes: [0x80 | channel, note.midi, 0] });
  }
  return events;
}

function toArrayBuffer(buf) {
  return buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength);
}

// ---- algorithm tests ----

test('detects all 24 major and minor scales', () => {
  for (let tonic = 0; tonic < 12; tonic++) {
    for (const mode of ['major', 'minor']) {
      const r = K.detectKey(scaleNotes(tonic, mode));
      assert.ok(r, `${K.KEY_NAMES[tonic]} ${mode} should be detected`);
      assert.equal(r.tonicIndex, tonic, `${mode} tonic ${tonic}`);
      assert.equal(r.keyName, K.KEY_NAMES[tonic]);
      assert.equal(r.mode, mode);
      assert.equal(r.displayName, `${K.KEY_NAMES[tonic]} ${mode}`);
      assert.equal(r.level, 'high');
      assert.equal(r.tied, false);
      assert.ok(r.gap > 0.05, `clear gap for ${r.displayName} (got ${r.gap})`);
      assert.ok(r.confidence >= 0.8);
    }
  }
});

test('built-in songs detect as their declared keys', () => {
  const [amazingGrace, howGreat] = loadBuiltInSongs();
  assert.equal(amazingGrace.keySource, 'builtin');
  assert.equal(howGreat.keySource, 'builtin');

  const g = K.detectKey(amazingGrace);
  assert.equal(g.keyName, amazingGrace.baseKey);
  assert.equal(g.displayName, 'G major');
  assert.equal(g.level, 'high');
  assert.ok(g.gap > 0.2);

  const c = K.detectKey(howGreat);
  assert.equal(c.keyName, howGreat.baseKey);
  assert.equal(c.displayName, 'C major');
  assert.equal(c.level, 'high');
  assert.ok(c.gap > 0.3);
});

test('representative major and minor melodies', () => {
  // C major hymn-like line (Twinkle)
  const twinkle = [72, 72, 79, 79, 81, 81, 79, 77, 77, 76, 76, 74, 74, 72].map(m => n(m, 1));
  assert.equal(K.detectKey(twinkle).displayName, 'C major');

  // C - G - Am - F worship chord loop
  const loop = [48, 52, 55, 43, 47, 50, 45, 48, 52, 41, 45, 48].map(m => n(m, 2));
  assert.equal(K.detectKey(loop).displayName, 'C major');

  // D minor melody with D/A bass
  const dMinor = [62, 65, 69, 67, 65, 64, 62, 50, 57].map(m => n(m, 2));
  const d = K.detectKey(dMinor);
  assert.equal(d.displayName, 'D minor');
  assert.equal(d.mode, 'minor');
  assert.equal(d.level, 'high');

  // A harmonic minor run (G# leading tone)
  const aHarmonic = [57, 59, 60, 62, 64, 65, 68, 69].map(m => n(m, 1));
  assert.equal(K.detectKey(aHarmonic).displayName, 'A minor');
});

test('transposing the input moves the detected key', () => {
  const gMajor = scaleNotes(7, 'major');
  assert.equal(K.detectKey(transpose(gMajor, 2)).displayName, 'A major');
  assert.equal(K.detectKey(transpose(gMajor, -3)).displayName, 'E major');
  assert.equal(K.detectKey(transpose(gMajor, 6)).displayName, 'Db major');
  assert.equal(K.detectKey(transpose(gMajor, -6)).displayName, 'Db major');

  const [amazingGrace, howGreat] = loadBuiltInSongs();
  const transposedSong = song => ({ ...song, tracks: song.tracks.map(t => ({ ...t, notes: transpose(t.notes, 2) })) });
  assert.equal(K.detectKey(transposedSong(amazingGrace)).displayName, 'A major');
  assert.equal(K.detectKey(transposedSong(howGreat)).displayName, 'D major');

  const dMinor = [62, 65, 69, 67, 65, 64, 62, 50, 57].map(m => n(m, 2));
  assert.equal(K.detectKey(transpose(dMinor, 3)).displayName, 'F minor');
  assert.equal(K.detectKey(transpose(dMinor, -2)).displayName, 'C minor');
});

test('duration weighting counts held notes more than short passing notes', () => {
  const longCMajor = [n(48, 4), n(55, 4), n(64, 4), n(60, 4)];
  const shortFSharp = Array.from({ length: 20 }, () => n(66, 0.05));
  const weighted = [...longCMajor, ...shortFSharp];

  const hist = K.pitchClassHistogram(weighted);
  assert.equal(hist.noteCount, 24);
  assert.ok(Math.abs(hist.histogram[0] - 8) < 1e-9); // C3 + C4 held 4 beats each
  assert.ok(Math.abs(hist.histogram[6] - 1) < 1e-9); // 20 short F# notes = 1 beat total
  assert.ok(Math.abs(hist.totalWeight - 17) < 1e-9);

  const r = K.detectKey(weighted);
  assert.equal(r.displayName, 'C major');
  assert.equal(r.level, 'high');

  // The same pitches without durations (plain note count) are dominated by the 20 F# notes.
  const unweighted = K.detectKey(weighted.map(x => ({ midi: x.midi })));
  assert.notEqual(unweighted.displayName, 'C major');

  // Missing durations behave like note count.
  const countHist = K.pitchClassHistogram([{ midi: 60 }, { midi: 64 }, { midi: 67 }, { midi: 64 }]);
  assert.deepEqual(countHist.histogram, [1, 0, 0, 0, 2, 0, 0, 1, 0, 0, 0, 0]);
  assert.equal(countHist.totalWeight, 4);
});

test('drum channel 10 and drum tracks are excluded from key detection', () => {
  const gMajorMelody = [67, 71, 69, 67, 62, 64, 67, 71, 74, 71, 69, 67].map(m => n(m, 1));
  // C/E/G-heavy percussion pitches on channel index 9 that would skew the result toward C major.
  const drums = [36, 48, 52, 55, 60, 64, 67, 72, 76, 79, 48, 52].map(m => n(m, 1, { channel: 9 }));

  const melodyOnly = K.detectKey(gMajorMelody);
  assert.equal(melodyOnly.displayName, 'G major');

  const withDrums = K.detectKey([...gMajorMelody, ...drums]);
  assert.equal(withDrums.displayName, melodyOnly.displayName);
  assert.equal(withDrums.score, melodyOnly.score);
  assert.equal(withDrums.noteCount, melodyOnly.noteCount);

  const drumTrack = {
    tracks: [
      { channel: 9, notes: drums.map(({ midi, durationBeats }) => ({ midi, durationBeats })) },
      { notes: gMajorMelody }
    ]
  };
  assert.equal(K.detectKey(drumTrack).displayName, 'G major');
  assert.equal(K.detectKey(drumTrack).score, melodyOnly.score);

  const drumFlagged = K.detectKey([...gMajorMelody, n(60, 4, { drum: true }), n(64, 4, { isDrum: true })]);
  assert.equal(drumFlagged.score, melodyOnly.score);

  const drumsOnly = K.detectKey(drums);
  assert.equal(drumsOnly, null);
  assert.equal(K.pitchClassHistogram(drums).noteCount, 0);
  assert.equal(K.collectNotes({ tracks: [{ channel: 9, notes: drums }] }).length, 0);
});

test('accepts note arrays, song objects and note lists', () => {
  const notes = [n(67, 1), n(71, 1), n(74, 1), n(69, 1), n(64, 1), n(67, 1)];
  const fromArray = K.detectKey(notes);
  const fromTracks = K.detectKey({ tracks: [{ notes }, { notes: transpose(notes, -12) }] });
  const fromNotes = K.detectKey({ notes });

  assert.equal(fromArray.displayName, 'G major');
  assert.equal(fromTracks.displayName, fromArray.displayName);
  assert.equal(fromNotes.displayName, fromArray.displayName);
  assert.equal(fromNotes.noteCount, 6);

  // Octave placement does not change the key.
  const low = K.detectKey(scaleNotes(0, 'major', 36));
  const high = K.detectKey(scaleNotes(0, 'major', 72));
  assert.equal(low.displayName, 'C major');
  assert.equal(high.displayName, 'C major');
  assert.ok(Math.abs(low.score - high.score) < 1e-9);
});

test('returns null for empty, silent or insufficient input', () => {
  assert.equal(K.detectKey([]), null);
  assert.equal(K.detectKey(null), null);
  assert.equal(K.detectKey(undefined), null);
  assert.equal(K.detectKey({}), null);
  assert.equal(K.detectKey({ tracks: [] }), null);
  assert.equal(K.detectKey([n(60), n(64)]), null); // fewer than 3 notes
  assert.equal(K.detectKey([n(60), n(60), n(60)]), null); // single pitch class only
  assert.equal(K.detectKey([{ midi: NaN }, { midi: 'bad' }, {}]), null);
  assert.equal(K.detectKey([n(60, 1), n(64, 1), n(67, 1)], { minNotes: 4 }), null);

  // minNotes can be relaxed explicitly.
  const twoNotes = K.detectKey([n(60), n(67)], { minNotes: 2 });
  assert.ok(twoNotes);
  assert.equal(twoNotes.noteCount, 2);
});

test('tied or atonal input is reported with zero confidence', () => {
  const chromatic = Array.from({ length: 12 }, (_, i) => n(60 + i, 1));
  const r = K.detectKey(chromatic);
  assert.ok(r);
  assert.equal(r.tied, true);
  assert.equal(r.confidence, 0);
  assert.equal(r.level, 'low');
  assert.ok(Math.abs(r.gap) < 1e-9);
  assert.equal(r.displayName, 'C major'); // deterministic pick when all correlations tie at 0

  const wholeTone = [0, 2, 4, 6, 8, 10].map(s => n(60 + s, 1));
  const w = K.detectKey(wholeTone);
  assert.ok(w);
  assert.equal(w.tied, true);
  assert.equal(w.confidence, 0);
  assert.equal(w.level, 'low');

  const uniform = K.scoreKeys(new Array(12).fill(1));
  assert.equal(uniform.length, 24);
  for (const c of uniform) assert.ok(Math.abs(c.score) < 1e-9);
});

test('result shape and candidate ordering', () => {
  const r = K.detectKey(scaleNotes(7, 'major'));
  assert.equal(r.tonicIndex, 7);
  assert.equal(r.keyName, 'G');
  assert.equal(r.mode, 'major');
  assert.equal(r.displayName, 'G major');
  assert.equal(typeof r.score, 'number');
  assert.ok(r.score > 0 && r.score <= 1);
  assert.ok(r.gap >= 0);
  assert.ok(r.confidence >= 0 && r.confidence <= 1);
  assert.ok(['high', 'medium', 'low'].includes(r.level));
  assert.equal(r.tied, false);
  assert.equal(r.noteCount, 8);
  assert.equal(r.totalWeight, 8);
  assert.ok(Array.isArray(r.candidates));
  assert.equal(r.candidates.length, 5);
  assert.equal(r.candidates[0].tonicIndex, r.tonicIndex);
  assert.equal(r.candidates[0].mode, r.mode);
  assert.deepEqual(r.runnerUp, r.candidates[1]);
  for (let i = 1; i < r.candidates.length; i++) {
    assert.ok(r.candidates[i - 1].score >= r.candidates[i].score);
  }

  assert.equal(K.keyDisplayName(0, 'major'), 'C major');
  assert.equal(K.keyDisplayName(13, 'major'), 'Db major');
  assert.equal(K.keyDisplayName(-1, 'minor'), 'B minor');
  assert.equal(K.MAJOR_PROFILE.length, 12);
  assert.equal(K.MINOR_PROFILE.length, 12);
  assert.equal(K.MAJOR_PROFILE[0], 6.35);
  assert.equal(K.MINOR_PROFILE[0], 6.33);
  assert.equal(K.pearson([1, 2, 3], [2, 4, 6]), 1);
  assert.equal(K.pearson([1, 1, 1], [1, 2, 3]), 0);
});

// ---- index.html integration tests (no browser needed) ----

test('parseStandardMidi upload detects and applies the key', () => {
  const parseStandardMidi = loadMidiParser();
  // D major: D3, A3, D4, F#4, A4, D5
  const melody = [
    { tick: 0, midi: 50, duration: 480 },
    { tick: 0, midi: 57, duration: 480 },
    { tick: 480, midi: 62, duration: 480 },
    { tick: 960, midi: 66, duration: 480 },
    { tick: 1440, midi: 69, duration: 480 },
    { tick: 1920, midi: 74, duration: 960 }
  ];
  // Percussion on MIDI channel 10 (status 0x99) must stay out of both playback and key detection.
  const drums = [
    { tick: 0, midi: 60, duration: 240 },
    { tick: 480, midi: 64, duration: 240 },
    { tick: 960, midi: 67, duration: 240 },
    { tick: 1440, midi: 72, duration: 240 }
  ];
  const file = midiFile([noteEvents(melody, 0), noteEvents(drums, 9)]);
  const parsed = parseStandardMidi(toArrayBuffer(file));

  assert.equal(parsed.baseKey, 'D');
  assert.equal(parsed.keySource, 'detected');
  assert.ok(parsed.keyDetection);
  assert.equal(parsed.keyDetection.displayName, 'D major');
  assert.equal(parsed.tracks.length, 1);
  assert.equal(parsed.tracks[0].notes.length, melody.length); // drums skipped by the parser
  assert.ok(parsed.tracks[0].notes.every(nt => nt.channel === undefined));

  // Too little pitched material falls back to the old default key C.
  const singleNote = midiFile([noteEvents([{ tick: 0, midi: 62, duration: 480 }], 0)]);
  const fallback = parseStandardMidi(toArrayBuffer(singleNote));
  assert.equal(fallback.baseKey, 'C');
  assert.equal(fallback.keySource, 'default');
  assert.equal(fallback.keyDetection, null);

  // A MIDI with only drums has no playable piano notes and still throws.
  const drumsOnly = midiFile([noteEvents(drums, 9)]);
  assert.throws(() => parseStandardMidi(toArrayBuffer(drumsOnly)), /재생 가능한 피아노 음표가 없는 MIDI 파일/);
});

test('index.html loads key-detector.js and wires the detection UI', () => {
  const scripts = [...html.matchAll(/<script\s+src="([^"]+)"/g)].map(m => m[1]);
  assert.ok(scripts.includes('key-detector.js'));
  assert.ok(scripts.indexOf('intro-engine.js') < scripts.indexOf('key-detector.js'));
  assert.ok(html.indexOf('<script src="key-detector.js"></script>') < html.indexOf('<style>'));

  assert.ok(html.includes('id="keyDetectLabel"'));
  assert.ok(html.includes('id="keyBaseControl"'));
  assert.ok(html.includes('id="keyBaseSelect"'));
  assert.ok(html.includes('KeyDetector.detectKey'));
  assert.ok(html.includes('currentKeyDetection'));
  assert.ok(html.includes('keyBaseOverride'));
  assert.ok(html.includes("keySource: 'builtin'"));
  assert.ok(html.includes("keySource: keyDetection ? 'detected' : 'default'"));

  // All inline JavaScript still parses.
  const inline = [...html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/gi)].map(m => m[1]).filter(Boolean);
  assert.ok(inline.length);
  for (const script of inline) new vm.Script(script);
});
