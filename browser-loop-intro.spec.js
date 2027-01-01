const {test,expect}=require('@playwright/test');
test.beforeEach(async({page})=>{await page.goto('http://127.0.0.1:8000/');await page.waitForFunction(()=>typeof Tone!=='undefined'&&document.querySelectorAll('.bar-cell').length===16)});

async function fillAndCommit(page, selector, value) {
  await page.fill(selector, String(value));
  await page.locator(selector).blur();
}
async function setLoopAB(page, a, b) {
  await fillAndCommit(page, '#loopStartBarInput', a);
  await fillAndCommit(page, '#loopEndBarInput', b);
}
async function setIntroAB(page, a, b) {
  await fillAndCommit(page, '#introStartBarInput', a);
  await fillAndCommit(page, '#introEndBarInput', b);
}

test('loop presets stay compatible and sync with the new A-B inputs', async ({ page }) => {
  await expect(page.locator('#loopRangeSelect')).toHaveValue('1-4');
  await expect(page.locator('#loopStartBarInput')).toHaveValue('1');
  await expect(page.locator('#loopEndBarInput')).toHaveValue('4');
  await page.selectOption('#loopRangeSelect', '9-16');
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (9~16)');
  await expect(page.locator('#loopStartBarInput')).toHaveValue('9');
  await expect(page.locator('#loopEndBarInput')).toHaveValue('16');
  await expect(page.locator('#loopRangeSelect')).toHaveValue('9-16');
  expect(await page.evaluate(() => ({ enabled: loopEnabled, s: loopStartBar, e: loopEndBar, loop: Tone.Transport.loop }))).toEqual({ enabled: true, s: 9, e: 16, loop: true });
});

test('free A-B loop: any range, 1-bar repeat, clamping and select sync', async ({ page }) => {
  await setLoopAB(page, 5, 6);
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (5~6)');
  await expect(page.locator('#loopRangeSelect')).toHaveValue('custom');
  const r = await page.evaluate(() => ({ enabled: loopEnabled, s: loopStartBar, e: loopEndBar, loop: Tone.Transport.loop, start: Tone.Transport.loopStart, end: Tone.Transport.loopEnd, bpm: Tone.Transport.bpm.value, intro: introPlan.beats, count: countPlan.durationQuarterNotes }));
  const beatSec = 60 / r.bpm;
  expect(r).toMatchObject({ enabled: true, s: 5, e: 6, loop: true, intro: 12, count: 3 });
  expect(r.start).toBeCloseTo((r.count + r.intro + 4 * 3) * beatSec, 3);
  expect(r.end).toBeCloseTo((r.count + r.intro + 6 * 3) * beatSec, 3);

  // 1-bar repeat (A === B)
  await setLoopAB(page, 7, 7);
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (7~7)');
  await expect(page.locator('#loopRangeSelect')).toHaveValue('custom');
  const one = await page.evaluate(() => ({ s: loopStartBar, e: loopEndBar, start: Tone.Transport.loopStart, end: Tone.Transport.loopEnd }));
  expect(one.s).toBe(7);
  expect(one.e).toBe(7);
  expect(one.end - one.start).toBeCloseTo(3 * beatSec, 3);

  // Range that matches a preset selects it again
  await setLoopAB(page, 13, 16);
  await expect(page.locator('#loopRangeSelect')).toHaveValue('13-16');
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (13~16)');

  // Out-of-range values are clamped to 1..totalBars, and A>B collapses to the edited boundary
  await setLoopAB(page, 40, 99);
  await expect(page.locator('#loopStartBarInput')).toHaveValue('16');
  await expect(page.locator('#loopEndBarInput')).toHaveValue('16');
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (16~16)');
  await fillAndCommit(page, '#loopEndBarInput', 0);
  await expect(page.locator('#loopStartBarInput')).toHaveValue('1');
  await expect(page.locator('#loopEndBarInput')).toHaveValue('1');
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (1~1)');
});

test('changing A-B while playing applies immediately without stopping playback', async ({ page }) => {
  await page.uncheck('#countInEnabledCheck');
  await page.uncheck('#introEnabledCheck');
  await page.click('#playPauseBtn');
  await expect.poll(() => page.evaluate(() => Tone.Transport.state)).toBe('started');

  await setLoopAB(page, 2, 2);
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (2~2)');
  expect(await page.evaluate(() => ({ state: Tone.Transport.state, loop: Tone.Transport.loop }))).toEqual({ state: 'started', loop: true });
  // Bar 2 repeats: the position stays on bar 2 past a full bar length (2.5s at 72bpm, 3/4).
  await expect.poll(() => page.evaluate(() => currentBar), { timeout: 9000 }).toBe(2);
  await page.waitForTimeout(300);
  const oneBar = [];
  for (let i = 0; i < 8; i++) { await page.waitForTimeout(450); oneBar.push(await page.evaluate(() => currentBar)); }
  expect([...new Set(oneBar)]).toEqual([2]);

  // Widen the loop to 3~4 while it is still playing: bars 3 and 4 now repeat.
  await setLoopAB(page, 3, 4);
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (3~4)');
  expect(await page.evaluate(() => Tone.Transport.state)).toBe('started');
  await expect.poll(() => page.evaluate(() => currentBar), { timeout: 9000 }).toBe(4);
  await page.waitForTimeout(300);
  const twoBars = [];
  for (let i = 0; i < 12; i++) { await page.waitForTimeout(450); twoBars.push(await page.evaluate(() => currentBar)); }
  expect([...new Set(twoBars)].sort()).toEqual([3, 4]);
});

test('1-bar repeat still consumes a queued key-up on the next bar boundary', async ({ page }) => {
  await page.uncheck('#countInEnabledCheck');
  await page.uncheck('#introEnabledCheck');
  await setLoopAB(page, 2, 2);
  const before = await page.locator('#keyDisplay').innerText();
  await page.click('#playPauseBtn');
  await expect.poll(() => page.evaluate(() => currentBar), { timeout: 8000 }).toBe(2);
  await page.click('#cueKeyHalfBtn');
  await expect.poll(() => page.locator('#keyDisplay').innerText(), { timeout: 12000 }).not.toBe(before);
  expect(await page.evaluate(() => ({ bar: currentBar, loop: Tone.Transport.loop, s: loopStartBar, e: loopEndBar, key: document.getElementById('keyDisplay').innerText }))).toMatchObject({ bar: 2, loop: true, s: 2, e: 2 });
  await page.click('#panicStopBtn');
});

test('intro presets 2/4/8 bars and custom range change the plan and reschedule', async ({ page }) => {
  await expect(page.locator('#introPresetSelect')).toHaveValue('4');
  await expect(page.locator('#introStartBarInput')).toHaveValue('1');
  await expect(page.locator('#introEndBarInput')).toHaveValue('4');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 1~4마디 (4마디)');
  expect(await page.evaluate(() => ({ s: introPlan.startBar, e: introPlan.endBar, bars: introPlan.bars, beats: introPlan.beats }))).toEqual({ s: 1, e: 4, bars: 4, beats: 12 });

  await page.selectOption('#introPresetSelect', '2');
  await expect(page.locator('#introEndBarInput')).toHaveValue('2');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 1~2마디 (2마디)');
  expect(await page.evaluate(() => ({ s: introPlan.startBar, e: introPlan.endBar, bars: introPlan.bars, beats: introPlan.beats }))).toEqual({ s: 1, e: 2, bars: 2, beats: 6 });
  expect(await page.evaluate(() => IntroTimeline.introNotes(currentSong, introPlan).length)).toBeGreaterThan(0);
  expect(await page.evaluate(() => Math.max(...IntroTimeline.introNotes(currentSong, introPlan).map(n => n.beat)))).toBeLessThan(6);

  await page.selectOption('#introPresetSelect', '8');
  await expect(page.locator('#introEndBarInput')).toHaveValue('8');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 1~8마디 (8마디)');
  expect(await page.evaluate(() => ({ s: introPlan.startBar, e: introPlan.endBar, bars: introPlan.bars, beats: introPlan.beats, loopStart: Tone.Transport.loopStart }))).toMatchObject({ s: 1, e: 8, bars: 8, beats: 24 });
  // Loop disabled -> loop range covers the whole body starting after the 8-bar intro (count 3 + intro 24 beats).
  expect(await page.evaluate(() => Tone.Transport.loopStart)).toBeCloseTo((3 + 24) * (60 / 72), 3);

  // Custom 5~6 is not a preset -> select shows 직접 지정
  await setIntroAB(page, 5, 6);
  await expect(page.locator('#introPresetSelect')).toHaveValue('custom');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 5~6마디 (2마디)');
  expect(await page.evaluate(() => ({ s: introPlan.startBar, e: introPlan.endBar, bars: introPlan.bars, beats: introPlan.beats }))).toEqual({ s: 5, e: 6, bars: 2, beats: 6 });
  // Editing one boundary pushes the other one (A>B never happens); matching a preset selects it automatically
  await fillAndCommit(page, '#introStartBarInput', 1);
  await expect(page.locator('#introEndBarInput')).toHaveValue('6');
  await expect(page.locator('#introPresetSelect')).toHaveValue('custom');
  await fillAndCommit(page, '#introEndBarInput', 4);
  await expect(page.locator('#introStartBarInput')).toHaveValue('1');
  await expect(page.locator('#introEndBarInput')).toHaveValue('4');
  await expect(page.locator('#introPresetSelect')).toHaveValue('4');
  expect(await page.evaluate(() => ({ s: introPlan.startBar, e: introPlan.endBar, bars: introPlan.bars, beats: introPlan.beats }))).toEqual({ s: 1, e: 4, bars: 4, beats: 12 });
});

test('intro 8-bar preset plays eight bars before the body starts', async ({ page }) => {
  await page.selectOption('#introPresetSelect', '8');
  await page.click('#playPauseBtn');
  await expect(page.locator('#introStatus')).toContainText('전주 중 (원곡 1~8마디)');
  // Past the old 4-bar boundary (count 3 + 12 beats = 15 beats = 12.5s) the 8-bar intro is still running.
  const ppq = await page.evaluate(() => Tone.Transport.PPQ);
  await expect.poll(() => page.evaluate(() => Tone.Transport.ticks), { timeout: 20000 }).toBeGreaterThan((3 + 12) * ppq);
  expect(await page.evaluate(() => ({ active: introActive, loop: Tone.Transport.loop, status: document.getElementById('introStatus').textContent }))).toMatchObject({ active: true, loop: false });
  expect(await page.evaluate(() => document.getElementById('introStatus').textContent)).toContain('/8마디');
  await page.click('#panicStopBtn');
});

test('intro can use the last 4 bars and plays the notes of those bars', async ({ page }) => {
  await page.selectOption('#introPresetSelect', 'last4');
  await expect(page.locator('#introStartBarInput')).toHaveValue('13');
  await expect(page.locator('#introEndBarInput')).toHaveValue('16');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 13~16마디 (4마디)');
  expect(await page.evaluate(() => ({ s: introPlan.startBar, e: introPlan.endBar, bars: introPlan.bars, beats: introPlan.beats, first: IntroTimeline.introNotes(currentSong, introPlan).map(n => n.beat).sort((a, b) => a - b)[0] }))).toEqual({ s: 13, e: 16, bars: 4, beats: 12, first: 0 });

  await page.evaluate(() => {
    window.__played = [];
    window.__boundary = (countPlan.durationQuarterNotes + introPlan.beats) * Tone.Transport.PPQ;
    const old = engine.triggerNote.bind(engine);
    engine.triggerNote = (midi, dur, time, vel) => { window.__played.push({ midi, ticks: Tone.Transport.getTicksAtTime(time) }); return old(midi, dur, time, vel); };
  });
  await page.click('#playPauseBtn');
  await expect(page.locator('#introStatus')).toContainText('원곡 13~16마디');
  await expect(page.locator('#positionDisplay')).toContainText('전주 13마디', { timeout: 8000 });
  await expect.poll(() => page.evaluate(() => window.__played.filter(n => n.ticks < window.__boundary).length), { timeout: 9000 }).toBeGreaterThan(0);
  const introPitches = await page.evaluate(() => [...new Set(window.__played.filter(n => n.ticks < window.__boundary).map(n => n.midi))].sort((a, b) => a - b));
  // Amazing Grace bars 13~16 (Em / D / G / G): melody 67,71,69,74,64 and accompaniment 40,47,55,59,50,57,62,66,43.
  expect(introPitches).toContain(67);
  expect(introPitches.every(m => [67, 71, 69, 74, 64, 40, 47, 55, 59, 50, 57, 62, 66, 43].includes(m))).toBe(true);
  await page.click('#panicStopBtn');
});

test('song change resets and clamps intro and loop ranges to the new song', async ({ page }) => {
  await page.selectOption('#introPresetSelect', 'last4');
  await page.selectOption('#loopRangeSelect', '13-16');
  await expect(page.locator('#introStartBarInput')).toHaveValue('13');

  // Switch to the other built-in song (16 bars, 4/4): intro resets to the default 4-bar intro.
  await page.selectOption('#presetSelect', 'how-great');
  await expect(page.locator('#introPresetSelect')).toHaveValue('4');
  await expect(page.locator('#introStartBarInput')).toHaveValue('1');
  await expect(page.locator('#introEndBarInput')).toHaveValue('4');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 1~4마디 (4마디)');
  await expect(page.locator('#loopStartBarInput')).toHaveValue('1');
  await expect(page.locator('#loopEndBarInput')).toHaveValue('4');
  await expect(page.locator('#loopRangeSelect')).toHaveValue('1-4');
  expect(await page.evaluate(() => ({ intro: { s: introPlan.startBar, e: introPlan.endBar, bars: introPlan.bars }, loopEnabled, loopStartBar, loopEndBar }))).toEqual({ intro: { s: 1, e: 4, bars: 4 }, loopEnabled: false, loopStartBar: 1, loopEndBar: 4 });

  // A shorter 5-bar song clamps every selection into 1..5.
  await page.evaluate(() => { const short = { ...currentSong, title: 'short 5 bars', totalBars: 5, lyricsByBar: {} }; loadSongObject(short); });
  await expect(page.locator('#introPresetSelect')).toHaveValue('4');
  await expect(page.locator('#introEndBarInput')).toHaveValue('4');
  await page.selectOption('#introPresetSelect', '8');
  await expect(page.locator('#introStartBarInput')).toHaveValue('1');
  await expect(page.locator('#introEndBarInput')).toHaveValue('5');
  await expect(page.locator('#introRangePreview')).toHaveText('원곡 1~5마디 (5마디)');
  expect(await page.evaluate(() => ({ s: introPlan.startBar, e: introPlan.endBar, bars: introPlan.bars }))).toEqual({ s: 1, e: 5, bars: 5 });
  await page.selectOption('#introPresetSelect', 'last4');
  await expect(page.locator('#introStartBarInput')).toHaveValue('2');
  await expect(page.locator('#introEndBarInput')).toHaveValue('5');
  await setLoopAB(page, 4, 9);
  await expect(page.locator('#loopStartBarInput')).toHaveValue('4');
  await expect(page.locator('#loopEndBarInput')).toHaveValue('5');
  await expect(page.locator('#loopToggleBtn')).toHaveText('구간 반복 ON (4~5)');
});
