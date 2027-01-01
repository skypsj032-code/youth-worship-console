'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const I = require('./intro-engine.js');

const song = {
  totalBars: 3, timeSigNum: 6, timeSigDen: 8,
  tracks: [{
    notes: [
      { beat: 0, midi: 60, velocity: .8, durationBeats: 1 },
      { beat: 8, midi: 62, velocity: .7, durationBeats: 3 },
      { beat: 9, midi: 64, velocity: .7, durationBeats: 1 }
    ]
  }]
};
// 16-bar 3/4 song with one note near the end of every bar.
const song16 = {
  totalBars: 16, timeSigNum: 3, timeSigDen: 4,
  tracks: [
    {
      notes: [
        { beat: 0, midi: 67, velocity: .72, durationBeats: 2 },
        { beat: 35, midi: 60, velocity: .5, durationBeats: 1 }, // last beat of bar 12
        { beat: 36, midi: 67, velocity: .75, durationBeats: 2 }, // bar 13
        { beat: 37, midi: 71, velocity: .72, durationBeats: 1 },
        { beat: 38, midi: 64, velocity: .7, durationBeats: 1 },
        { beat: 39, midi: 40, velocity: .54, durationBeats: 2.8 }, // bar 14
        { beat: 46, midi: 62, velocity: .6, durationBeats: 5 }, // long note crossing bar 16 end
        { beat: 48, midi: 43, velocity: .5, durationBeats: 3 } // bar 17 (beyond totalBars)
      ]
    },
    { notes: [{ beat: 36.5, midi: 52, velocity: .4, durationBeats: .5 }] }
  ]
};

test('intro short song, denominator and disabled', () => {
  assert.deepEqual(I.plan(song, true), { bars: 3, barBeats: 3, beats: 9 });
  assert.equal(I.plan(song, false).beats, 0);
  assert.equal(I.plan({ ...song, totalBars: 12 }, true).bars, 4);
});

test('intro uses only original notes and cuts boundary', () => {
  const notes = I.introNotes(song, I.plan(song, true));
  assert.equal(notes.length, 2);
  assert.equal(notes[0].midi, 60);
  assert.equal(notes[1].durationBeats, 1);
});

test('loop and jump address body and do not repeat intro', () => {
  const p = I.plan(song, true);
  assert.deepEqual(I.loopRange(song, p, true, 2, 3), { start: 12, end: 18 });
  assert.equal(I.jumpBeat(p, 1), 9);
  assert.equal(I.jumpBeat(p, 3), 15);
});

test('intro loop stays disabled during intro and re-enabled for body', () => {
  assert.equal(I.shouldLoop(true), false);
  assert.equal(I.shouldLoop(false), true);
});

test('inline JavaScript parses', () => {
  const html = fs.readFileSync('index.html', 'utf8');
  const scripts = [...html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/gi)].map(m => m[1]).filter(Boolean);
  assert.ok(scripts.length);
  for (const script of scripts) new vm.Script(script);
});

test('count-in 3/4 4/4 and compound 6/8', () => {
  assert.deepEqual(I.countInPlan({ timeSigNum: 3, timeSigDen: 4 }, true), { enabled: true, count: 3, beatQuarterNotes: 1, durationQuarterNotes: 3, clicks: [0, 1, 2] });
  assert.deepEqual(I.countInPlan({ timeSigNum: 4, timeSigDen: 4 }, true), { enabled: true, count: 4, beatQuarterNotes: 1, durationQuarterNotes: 4, clicks: [0, 1, 2, 3] });
  assert.deepEqual(I.countInPlan({ timeSigNum: 6, timeSigDen: 8 }, true), { enabled: true, count: 2, beatQuarterNotes: 1.5, durationQuarterNotes: 3, clicks: [0, 1.5] });
  assert.deepEqual(I.countInPlan({ timeSigNum: 6, timeSigDen: 8 }, false), { enabled: false, count: 0, beatQuarterNotes: 1.5, durationQuarterNotes: 0, clicks: [] });
});

test('plan without options keeps the legacy shape and default 4 bars', () => {
  const p = I.plan(song16, true);
  assert.deepEqual(p, { bars: 4, barBeats: 3, beats: 12 });
  assert.deepEqual(Object.keys(p).sort(), ['barBeats', 'bars', 'beats']);
  assert.deepEqual(I.plan(song16, false), { bars: 0, barBeats: 3, beats: 0 });
});

test('plan accepts custom startBar + bars and startBar + endBar', () => {
  assert.deepEqual(I.plan(song16, true, { startBar: 13, bars: 4 }), { startBar: 13, endBar: 16, bars: 4, barBeats: 3, beats: 12 });
  assert.deepEqual(I.plan(song16, true, { startBar: 9, endBar: 16 }), { startBar: 9, endBar: 16, bars: 8, barBeats: 3, beats: 24 });
  assert.deepEqual(I.plan(song16, true, { startBar: 1, bars: 2 }), { startBar: 1, endBar: 2, bars: 2, barBeats: 3, beats: 6 });
  assert.deepEqual(I.plan(song16, true, { startBar: 6, endBar: 6 }), { startBar: 6, endBar: 6, bars: 1, barBeats: 3, beats: 3 });
  // endBar takes priority over bars when both are supplied.
  assert.equal(I.plan(song16, true, { startBar: 13, bars: 2, endBar: 16 }).endBar, 16);
});

test('plan clamps custom ranges into 1..totalBars', () => {
  assert.equal(I.plan(song16, true, { startBar: 0, bars: 4 }).startBar, 1);
  assert.equal(I.plan(song16, true, { startBar: 1, bars: 99 }).endBar, 16);
  assert.deepEqual(I.plan(song16, true, { startBar: 13, bars: 8 }), { startBar: 13, endBar: 16, bars: 4, barBeats: 3, beats: 12 });
  assert.deepEqual(I.plan(song16, true, { startBar: 9, bars: 8 }), { startBar: 9, endBar: 16, bars: 8, barBeats: 3, beats: 24 });
  assert.deepEqual(I.plan(song16, true, { startBar: 99, endBar: 120 }), { startBar: 16, endBar: 16, bars: 1, barBeats: 3, beats: 3 });
  assert.deepEqual(I.plan(song16, true, { startBar: 9, endBar: 4 }), { startBar: 9, endBar: 9, bars: 1, barBeats: 3, beats: 3 });
  assert.deepEqual(I.plan(song16, true, { startBar: 13, endBar: 99 }), { startBar: 13, endBar: 16, bars: 4, barBeats: 3, beats: 12 });
  assert.deepEqual(I.plan(song16, true, { startBar: 3, bars: 0 }), { startBar: 3, endBar: 3, bars: 1, barBeats: 3, beats: 3 });
  assert.deepEqual(I.plan(song16, true, { startBar: 'x', bars: 'y' }), { startBar: 1, endBar: 4, bars: 4, barBeats: 3, beats: 12 });
  // Short songs clamp to their own totalBars.
  assert.deepEqual(I.plan({ ...song16, totalBars: 3 }, true, { startBar: 1, bars: 8 }), { startBar: 1, endBar: 3, bars: 3, barBeats: 3, beats: 9 });
  assert.deepEqual(I.plan({ ...song16, totalBars: 3 }, true, { startBar: 2, endBar: 3 }), { startBar: 2, endBar: 3, bars: 2, barBeats: 3, beats: 6 });
});

test('plan disabled with options keeps the range but zero length', () => {
  const p = I.plan(song16, false, { startBar: 13, endBar: 16 });
  assert.equal(p.startBar, 13);
  assert.equal(p.endBar, 16);
  assert.equal(p.bars, 0);
  assert.equal(p.beats, 0);
});

test('presetRange covers 2/4/8 bars and last 4 bars', () => {
  assert.deepEqual(I.presetRange(song16, '2'), { startBar: 1, endBar: 2 });
  assert.deepEqual(I.presetRange(song16, '4'), { startBar: 1, endBar: 4 });
  assert.deepEqual(I.presetRange(song16, '8'), { startBar: 1, endBar: 8 });
  assert.deepEqual(I.presetRange(song16, 'last4'), { startBar: 13, endBar: 16 });
  assert.deepEqual(I.presetRange({ ...song16, totalBars: 3 }, '8'), { startBar: 1, endBar: 3 });
  assert.deepEqual(I.presetRange({ ...song16, totalBars: 3 }, 'last4'), { startBar: 1, endBar: 3 });
  assert.deepEqual(I.presetRange(song16, 'unknown'), { startBar: 1, endBar: 4 });
  const r = I.presetRange(song16, 'last4');
  assert.deepEqual(I.plan(song16, true, r), { startBar: 13, endBar: 16, bars: 4, barBeats: 3, beats: 12 });
});

test('introNotes maps notes from the selected startBar onto intro beat 0', () => {
  const p = I.plan(song16, true, { startBar: 13, endBar: 16 });
  const notes = I.introNotes(song16, p);
  // Bar 13..16 => source beats 36..48 (exclusive); beat 35 and beat 48 are excluded.
  assert.deepEqual(notes.map(n => [n.trackIndex, n.beat, n.midi]), [
    [0, 0, 67],
    [0, 1, 71],
    [0, 2, 64],
    [0, 3, 40],
    [0, 10, 62],
    [1, 0.5, 52]
  ]);
  // The note at beat 46 (duration 5) is cut at the intro end (beat 12).
  assert.equal(notes.find(n => n.midi === 62).durationBeats, 2);
  assert.equal(notes.find(n => n.midi === 67).durationBeats, 2);
});

test('introNotes with startBar 1 is identical to the legacy mapping', () => {
  const legacyPlan = { bars: 2, barBeats: 3, beats: 6 };
  const withOptions = I.plan(song16, true, { startBar: 1, bars: 2 });
  assert.deepEqual(I.introNotes(song16, withOptions), I.introNotes(song16, legacyPlan));
  assert.deepEqual(I.introNotes(song, I.plan(song, true)), [
    { trackIndex: 0, beat: 0, midi: 60, velocity: .8, durationBeats: 1 },
    { trackIndex: 0, beat: 8, midi: 62, velocity: .7, durationBeats: 1 }
  ]);
  assert.deepEqual(I.introNotes(song16, I.plan(song16, false)), []);
});

test('loop and jump offsets follow the custom intro length', () => {
  const p = I.plan(song16, true, { startBar: 13, endBar: 16 });
  assert.equal(I.jumpBeat(p, 1), 12);
  assert.equal(I.jumpBeat(p, 5), 24);
  assert.deepEqual(I.loopRange(song16, p, true, 2, 3), { start: 15, end: 21 });
});
