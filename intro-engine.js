/* Intro timeline helpers plus a testable one-bar count-in plan. */
(function (root) {
  'use strict';

  function toInt(value, fallback) {
    const n = Math.floor(Number(value));
    return Number.isFinite(n) ? n : fallback;
  }

  function clampInt(value, min, max, fallback) {
    const n = toInt(value, fallback);
    return Math.min(max, Math.max(min, n));
  }

  function totalBarsOf(song) {
    return Math.max(0, toInt(song && song.totalBars, 0));
  }

  // Named intro length presets: '2', '4', '8' (from bar 1) or 'last4' (last four bars).
  // Anything else falls back to the default 4-bar intro from bar 1.
  function presetRange(song, preset) {
    const maxBar = Math.max(1, totalBarsOf(song));
    if (preset === 'last4' || preset === 'last') {
      return { startBar: Math.max(1, maxBar - 3), endBar: maxBar };
    }
    const n = toInt(preset, 4);
    const bars = n > 0 ? n : 4;
    return { startBar: 1, endBar: Math.min(maxBar, bars) };
  }

  // options: omitted -> legacy intro (startBar 1, bars = min(4, totalBars)).
  // options: { startBar, bars } or { startBar, endBar } (endBar wins when both are given),
  // clamped into 1..totalBars. Disabled always yields bars: 0 / beats: 0.
  function plan(song, enabled, options) {
    const barBeats = (song.timeSigNum || 4) * 4 / (song.timeSigDen || 4);
    const totalBars = totalBarsOf(song);
    if (!options) {
      const bars = enabled ? Math.min(4, totalBars) : 0;
      return { bars, barBeats, beats: bars * barBeats };
    }
    const maxBar = Math.max(1, totalBars);
    const startBar = clampInt(options.startBar, 1, maxBar, 1);
    const maxBars = Math.max(1, maxBar - startBar + 1);
    let endBar;
    if (options.endBar !== undefined && options.endBar !== null) {
      endBar = clampInt(options.endBar, startBar, maxBar, startBar);
    } else {
      const wanted = clampInt(options.bars, 1, maxBars, Math.min(4, maxBars));
      endBar = startBar + Math.min(wanted, maxBars) - 1;
    }
    const bars = enabled && totalBars > 0 ? endBar - startBar + 1 : 0;
    return { startBar, endBar, bars, barBeats, beats: bars * barBeats };
  }

  // Intro notes are taken from the selected original bars (p.startBar, default 1) and mapped
  // onto the intro timeline starting at beat 0. Durations are cut at the intro end.
  function introNotes(song, p) {
    const startBar = Math.max(1, toInt(p.startBar, 1));
    const sourceStartBeat = (startBar - 1) * p.barBeats;
    const sourceEndBeat = sourceStartBeat + p.beats;
    return song.tracks.flatMap((track, trackIndex) =>
      track.notes
        .filter(note => note.beat >= sourceStartBeat && note.beat < sourceEndBeat)
        .map(note => ({
          trackIndex,
          beat: note.beat - sourceStartBeat,
          midi: note.midi,
          velocity: note.velocity,
          durationBeats: Math.min(note.durationBeats, sourceEndBeat - note.beat)
        }))
    );
  }

  function loopRange(song, p, enabled, start, end) {
    return { start: p.beats + (enabled ? (start - 1) * p.barBeats : 0), end: p.beats + (enabled ? end : song.totalBars) * p.barBeats };
  }

  function jumpBeat(p, bar) {
    return p.beats + (bar - 1) * p.barBeats;
  }

  function shouldLoop(introActive) {
    return !introActive;
  }

  function countInPlan(song, enabled) {
    const n = song.timeSigNum || 4, d = song.timeSigDen || 4;
    const compound = d === 8 && n >= 6 && n % 3 === 0;
    const count = compound ? n / 3 : n;
    const unit = (compound ? 3 : 1) * 4 / d;
    return {
      enabled: !!enabled,
      count: enabled ? count : 0,
      beatQuarterNotes: unit,
      durationQuarterNotes: enabled ? n * 4 / d : 0,
      clicks: enabled ? Array.from({ length: count }, (_, i) => i * unit) : []
    };
  }

  const api = { plan, presetRange, introNotes, loopRange, jumpBeat, shouldLoop, countInPlan };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  if (root) root.IntroTimeline = api;
})(typeof globalThis !== 'undefined' ? globalThis : this);
