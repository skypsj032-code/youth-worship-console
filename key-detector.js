/* Krumhansl-Schmuckler key detection for MIDI note lists / songs (pure JS, UMD). */
(function (root) {
  'use strict';

  // Krumhansl & Schmuckler (1990) probe-tone key profiles. Index 0 = tonic, 12 pitch classes.
  const MAJOR_PROFILE = Object.freeze([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]);
  const MINOR_PROFILE = Object.freeze([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]);
  // Same spelling as index.html KEYS (Db/Eb/Gb/Ab/Bb) so detected names drop straight into baseKey.
  const KEY_NAMES = Object.freeze(['C', 'Db', 'D', 'Eb', 'E', 'F', 'Gb', 'G', 'Ab', 'A', 'Bb', 'B']);
  const MODES = Object.freeze(['major', 'minor']);
  const DRUM_CHANNEL = 9; // MIDI channel 10 in 0-based numbering (GM percussion)
  const DEFAULT_MIN_NOTES = 3;
  const TIE_EPSILON = 1e-9;
  const HIGH_GAP = 0.04;       // best minus runner-up correlation
  const MEDIUM_GAP = 0.015;
  const CONFIDENCE_FULL_GAP = 0.06; // gap at which confidence reaches 1

  function isDrumNote(note) {
    if (!note) return false;
    return note.channel === DRUM_CHANNEL || note.drum === true || note.isDrum === true || note.percussion === true;
  }

  function isDrumTrack(track) {
    if (!track) return false;
    return track.channel === DRUM_CHANNEL || track.drum === true || track.isDrum === true || track.percussion === true;
  }

  // Accepts a note array or a song object ({ tracks: [{ notes }] } / { notes }). Drum tracks and notes are dropped.
  function collectNotes(input) {
    if (!input) return [];
    const out = [];
    if (Array.isArray(input)) {
      for (const note of input) {
        if (note && !isDrumNote(note)) out.push(note);
      }
      return out;
    }
    const tracks = Array.isArray(input.tracks) ? input.tracks : (Array.isArray(input.notes) ? [input] : []);
    for (const track of tracks) {
      if (!track || isDrumTrack(track)) continue;
      const notes = Array.isArray(track.notes) ? track.notes : [];
      for (const note of notes) {
        if (note && !isDrumNote(note)) out.push(note);
      }
    }
    return out;
  }

  function noteWeight(note) {
    const raw = note.durationBeats !== undefined ? note.durationBeats : note.duration;
    const d = Number(raw);
    return Number.isFinite(d) && d > 0 ? d : 1;
  }

  function notePitchClass(note) {
    const raw = note.midi !== undefined ? note.midi : note.pitch;
    const midi = Number(raw);
    if (!Number.isFinite(midi)) return -1;
    return ((Math.round(midi) % 12) + 12) % 12;
  }

  // Duration-weighted pitch-class histogram (equal durations behave like a plain note count).
  function pitchClassHistogram(input) {
    const notes = collectNotes(input);
    const histogram = new Array(12).fill(0);
    let noteCount = 0;
    let totalWeight = 0;
    let invalidNotes = 0;
    for (const note of notes) {
      const pc = notePitchClass(note);
      if (pc < 0) { invalidNotes++; continue; }
      const w = noteWeight(note);
      histogram[pc] += w;
      noteCount++;
      totalWeight += w;
    }
    return { histogram, noteCount, totalWeight, invalidNotes };
  }

  function pearson(x, y) {
    const n = Array.isArray(x) ? x.length : 0;
    if (!n || !Array.isArray(y) || y.length !== n) return 0;
    let sumX = 0, sumY = 0;
    for (let i = 0; i < n; i++) { sumX += x[i]; sumY += y[i]; }
    const meanX = sumX / n, meanY = sumY / n;
    let cov = 0, varX = 0, varY = 0;
    for (let i = 0; i < n; i++) {
      const dx = x[i] - meanX, dy = y[i] - meanY;
      cov += dx * dy;
      varX += dx * dx;
      varY += dy * dy;
    }
    if (varX <= 0 || varY <= 0) return 0;
    return cov / Math.sqrt(varX * varY);
  }

  function keyDisplayName(tonicIndex, mode) {
    const t = ((Math.round(tonicIndex) % 12) + 12) % 12;
    return `${KEY_NAMES[t]} ${mode}`;
  }

  // Expected pitch-class distribution for a key: rotate the profile so profile[0] lands on the tonic.
  function rotatedProfile(profile, tonicIndex) {
    const t = ((tonicIndex % 12) + 12) % 12;
    const out = new Array(12);
    for (let pc = 0; pc < 12; pc++) out[pc] = profile[(pc - t + 12) % 12];
    return out;
  }

  // Pearson correlation of the histogram against all 24 major/minor keys, best first.
  function scoreKeys(histogram) {
    const h = Array.isArray(histogram) ? histogram : (histogram && Array.isArray(histogram.histogram) ? histogram.histogram : []);
    const results = [];
    for (let tonic = 0; tonic < 12; tonic++) {
      for (const mode of MODES) {
        const profile = mode === 'major' ? MAJOR_PROFILE : MINOR_PROFILE;
        const score = pearson(h, rotatedProfile(profile, tonic));
        results.push({
          tonicIndex: tonic,
          keyName: KEY_NAMES[tonic],
          mode,
          displayName: keyDisplayName(tonic, mode),
          score
        });
      }
    }
    results.sort((a, b) => {
      if (Math.abs(b.score - a.score) > TIE_EPSILON) return b.score - a.score;
      if (a.tonicIndex !== b.tonicIndex) return a.tonicIndex - b.tonicIndex;
      return a.mode === 'major' ? -1 : 1;
    });
    return results;
  }

  // Returns the detected key or null when there is not enough pitched material to tell.
  function detectKey(input, options) {
    const opts = options || {};
    const minNotes = Number.isFinite(opts.minNotes) ? opts.minNotes : DEFAULT_MIN_NOTES;
    const hist = pitchClassHistogram(input);
    if (hist.noteCount < minNotes || hist.totalWeight <= 0) return null;
    if (hist.histogram.filter(v => v > 0).length < 2) return null; // a single pitch has no key information

    const scores = scoreKeys(hist.histogram);
    const best = scores[0];
    const second = scores[1];
    const gap = Math.max(0, best.score - second.score);
    const tied = gap <= TIE_EPSILON;
    const confidence = tied ? 0 : Math.max(0, Math.min(1, gap / CONFIDENCE_FULL_GAP));
    const level = tied || gap < MEDIUM_GAP ? 'low' : (gap >= HIGH_GAP ? 'high' : 'medium');

    return {
      tonicIndex: best.tonicIndex,
      keyName: best.keyName,
      mode: best.mode,
      displayName: best.displayName,
      score: best.score,
      gap,
      confidence,
      level,
      tied,
      noteCount: hist.noteCount,
      totalWeight: hist.totalWeight,
      runnerUp: {
        tonicIndex: second.tonicIndex,
        keyName: second.keyName,
        mode: second.mode,
        displayName: second.displayName,
        score: second.score
      },
      candidates: scores.slice(0, 5)
    };
  }

  const api = {
    MAJOR_PROFILE,
    MINOR_PROFILE,
    KEY_NAMES,
    DRUM_CHANNEL,
    isDrumNote,
    isDrumTrack,
    collectNotes,
    pitchClassHistogram,
    pearson,
    rotatedProfile,
    scoreKeys,
    keyDisplayName,
    detectKey
  };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  if (root) root.KeyDetector = api;
})(typeof globalThis !== 'undefined' ? globalThis : this);
