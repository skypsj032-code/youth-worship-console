const {test,expect}=require('@playwright/test');

// Minimal Standard MIDI File writer (format 1, 480 ticks per beat) for upload tests.
function vlq(value){const bytes=[value&0x7f];let v=value>>>7;while(v>0){bytes.unshift((v&0x7f)|0x80);v>>>=7;}return bytes;}
function midiFile(tracks,ticksPerBeat=480){
  const header=Buffer.alloc(14);header.write('MThd',0,'ascii');header.writeUInt32BE(6,4);header.writeUInt16BE(1,8);header.writeUInt16BE(tracks.length,10);header.writeUInt16BE(ticksPerBeat,12);
  const chunks=tracks.map(events=>{
    const sorted=events.slice().sort((a,b)=>a.tick-b.tick||a.order-b.order);
    const bytes=[];let last=0;
    for(const ev of sorted){bytes.push(...vlq(ev.tick-last),...ev.bytes);last=ev.tick;}
    bytes.push(0x00,0xff,0x2f,0x00);
    const head=Buffer.alloc(8);head.write('MTrk',0,'ascii');head.writeUInt32BE(bytes.length,4);
    return Buffer.concat([head,Buffer.from(bytes)]);
  });
  return Buffer.concat([header,...chunks]);
}
function noteEvents(notes,channel=0){
  const events=[];
  for(const note of notes){
    events.push({tick:note.tick,order:1,bytes:[0x90|channel,note.midi,note.velocity||100]});
    events.push({tick:note.tick+(note.duration||480),order:0,bytes:[0x80|channel,note.midi,0]});
  }
  return events;
}

test.beforeEach(async({page})=>{
  await page.goto('http://127.0.0.1:8000/');
  await page.waitForFunction(()=>typeof Tone!=='undefined'&&document.querySelectorAll('.bar-cell').length===16);
});

test('built-in songs show auto-detected key matching the declared key', async({page})=>{
  await expect(page.locator('#keyDisplay')).toHaveText('G (0)');
  await expect(page.locator('#keyDetectLabel')).toContainText('자동 감지: G major (신뢰도 높음)');
  await expect(page.locator('#keyDetectLabel')).toContainText('내장 지정 키 G와 일치');
  await expect(page.locator('#keyBaseControl')).toBeHidden();
  expect(await page.evaluate(()=>({key:currentKeyDetection.result.keyName,mode:currentKeyDetection.result.mode,matches:currentKeyDetection.declaredMatches,source:currentKeyDetection.source,baseKey:currentSong.baseKey}))).toEqual({key:'G',mode:'major',matches:true,source:'builtin',baseKey:'G'});

  await page.selectOption('#presetSelect','how-great');
  await expect(page.locator('#keyDisplay')).toHaveText('C (0)');
  await expect(page.locator('#keyDetectLabel')).toContainText('자동 감지: C major (신뢰도 높음)');
  await expect(page.locator('#keyDetectLabel')).toContainText('내장 지정 키 C와 일치');
  expect(await page.evaluate(()=>({baseKey:currentSong.baseKey,semi:getCurrentKeySemi()}))).toEqual({baseKey:'C',semi:0});
});

test('manual key change is kept and labelled', async({page})=>{
  await page.click('#keyUpBtn');
  await page.click('#keyUpBtn');
  await expect(page.locator('#keyDisplay')).toHaveText('A (+2)');
  await expect(page.locator('#padKeyText')).toHaveText('A');
  await expect(page.locator('#keyDetectLabel')).toContainText('수동 조옮김 +2 → 현재 A키');

  // Re-scheduling (intro toggle, loop selection) must not overwrite the manual choice.
  await page.uncheck('#introEnabledCheck');
  await page.check('#introEnabledCheck');
  await page.selectOption('#loopRangeSelect','5-8');
  await expect(page.locator('#keyDisplay')).toHaveText('A (+2)');
  expect(await page.evaluate(()=>getCurrentKeySemi())).toBe(9);

  await page.click('#keyDownBtn');
  await page.click('#keyDownBtn');
  await expect(page.locator('#keyDisplay')).toHaveText('G (0)');
  await expect(page.locator('#keyDetectLabel')).not.toContainText('수동 조옮김');
});

test('uploaded MIDI applies the detected key to key state and worship pad', async({page})=>{
  // D major: D3 A3 D4 F#4 A4 D5 plus C/E/G percussion on channel 10 (0x99) that must be ignored.
  const melody=[{tick:0,midi:50,duration:480},{tick:0,midi:57,duration:480},{tick:480,midi:62,duration:480},{tick:960,midi:66,duration:480},{tick:1440,midi:69,duration:480},{tick:1920,midi:74,duration:960}];
  const drums=[{tick:0,midi:60,duration:240},{tick:480,midi:64,duration:240},{tick:960,midi:67,duration:240},{tick:1440,midi:72,duration:240}];
  const buffer=midiFile([noteEvents(melody,0),noteEvents(drums,9)]);

  await page.setInputFiles('#midiFileInput',{name:'d-major-test.mid',mimeType:'audio/midi',buffer});
  await expect(page.locator('#songTitleLabel')).toHaveText('d-major-test');
  await expect(page.locator('#keyDisplay')).toHaveText('D (0)');
  await expect(page.locator('#padKeyText')).toHaveText('D');
  await expect(page.locator('#keyDetectLabel')).toContainText('자동 감지: D major (신뢰도 높음)');
  await expect(page.locator('#keyBaseControl')).toBeVisible();
  expect(await page.locator('#keyBaseSelect').inputValue()).toBe('D');
  expect(await page.evaluate(()=>({baseKey:currentSong.baseKey,source:currentSong.keySource,detected:currentSong.keyDetection.displayName,semi:getCurrentKeySemi(),name:getCurrentKeyName(),tracks:currentSong.tracks.length,notes:currentSong.tracks[0].notes.length,drums:currentSong.tracks.some(t=>t.notes.some(n=>n.midi===72&&n.beat===3))}))).toEqual({baseKey:'D',source:'detected',detected:'D major',semi:2,name:'D',tracks:1,notes:6,drums:false});

  // Worship pad starts on the detected key (D): D2 D3 A3 D4 E4.
  await page.click('#worshipPadBtn');
  await expect.poll(()=>page.evaluate(()=>engine.padActive)).toBe(true);
  expect(await page.evaluate(()=>engine.padNotes)).toEqual(['D2','D3','A3','D4','E4']);
  await page.click('#worshipPadBtn');

  // Manual transpose still works after upload and is shown next to the detected key.
  await page.click('#keyUpBtn');
  await expect(page.locator('#keyDisplay')).toHaveText('Eb (+1)');
  await expect(page.locator('#keyDetectLabel')).toContainText('수동 조옮김 +1 → 현재 Eb키');
  expect(await page.evaluate(()=>getCurrentKeySemi())).toBe(3);
});

test('low confidence or insufficient upload shows the safe fallback', async({page})=>{
  const chromatic=Array.from({length:12},(_,i)=>({tick:i*480,midi:60+i,duration:480}));
  await page.setInputFiles('#midiFileInput',{name:'chromatic.mid',mimeType:'audio/midi',buffer:midiFile([noteEvents(chromatic,0)])});
  await expect(page.locator('#songTitleLabel')).toHaveText('chromatic');
  await expect(page.locator('#keyDetectLabel')).toContainText('신뢰도 낮음');
  await expect(page.locator('#keyDetectLabel')).toContainText('동률 후보 있음');
  expect(await page.evaluate(()=>({tied:currentSong.keyDetection.tied,source:currentSong.keySource,baseKey:currentSong.baseKey}))).toEqual({tied:true,source:'detected',baseKey:'C'});

  await page.setInputFiles('#midiFileInput',{name:'one-note.mid',mimeType:'audio/midi',buffer:midiFile([noteEvents([{tick:0,midi:62,duration:480}],0)])});
  await expect(page.locator('#songTitleLabel')).toHaveText('one-note');
  await expect(page.locator('#keyDetectLabel')).toContainText('키 자동 감지 불가 (음표 부족)');
  await expect(page.locator('#keyDetectLabel')).toContainText('기본 C키로 시작');
  await expect(page.locator('#keyDisplay')).toHaveText('C (0)');
  expect(await page.evaluate(()=>({detection:currentSong.keyDetection,source:currentSong.keySource,baseKey:currentSong.baseKey}))).toEqual({detection:null,source:'default',baseKey:'C'});
});

test('base key select corrects the detected key without transposing MIDI playback', async({page})=>{
  // Chromatic run: the automatic detection is a low-confidence tie, so the user overrides the base key.
  const chromatic=Array.from({length:12},(_,i)=>({tick:i*480,midi:60+i,duration:480}));
  await page.setInputFiles('#midiFileInput',{name:'chromatic.mid',mimeType:'audio/midi',buffer:midiFile([noteEvents(chromatic,0)])});
  await expect(page.locator('#songTitleLabel')).toHaveText('chromatic');
  await expect(page.locator('#keyBaseControl')).toBeVisible();
  await expect(page.locator('#keyBaseSelect')).toHaveValue('C');

  await page.selectOption('#keyBaseSelect','D');
  await expect(page.locator('#keyDisplay')).toHaveText('D (0)');
  await expect(page.locator('#padKeyText')).toHaveText('D');
  await expect(page.locator('#keyDetectLabel')).toContainText('자동 감지: C major (신뢰도 낮음)');
  await expect(page.locator('#keyDetectLabel')).toContainText('수동 기준 키 D 적용 중');
  expect(await page.evaluate(()=>({base:currentSong.baseKey,semi:getCurrentKeySemi(),override:keyBaseOverride,notes:currentSong.tracks[0].notes.map(n=>n.midi)}))).toEqual({base:'D',semi:2,override:'D',notes:[60,61,62,63,64,65,66,67,68,69,70,71]});

  // Pad follows the corrected base key, while MIDI notes keep their original pitches.
  await page.click('#worshipPadBtn');
  await expect.poll(()=>page.evaluate(()=>engine.padActive)).toBe(true);
  expect(await page.evaluate(()=>engine.padNotes)).toEqual(['D2','D3','A3','D4','E4']);
  await page.click('#worshipPadBtn');

  // Transposition still composes on top of the corrected base key.
  await page.click('#keyUpBtn');
  await expect(page.locator('#keyDisplay')).toHaveText('Eb (+1)');
  await expect(page.locator('#keyDetectLabel')).toContainText('수동 조옮김 +1 → 현재 Eb키');
  await page.uncheck('#introEnabledCheck');
  await page.check('#introEnabledCheck');
  await expect(page.locator('#keyDisplay')).toHaveText('Eb (+1)');
  expect(await page.evaluate(()=>({base:currentSong.baseKey,notes:currentSong.tracks[0].notes.map(n=>n.midi)}))).toEqual({base:'D',notes:[60,61,62,63,64,65,66,67,68,69,70,71]});

  // Loading another song resets the manual override.
  await page.setInputFiles('#midiFileInput',{name:'one-note.mid',mimeType:'audio/midi',buffer:midiFile([noteEvents([{tick:0,midi:62,duration:480}],0)])});
  await expect(page.locator('#songTitleLabel')).toHaveText('one-note');
  await expect(page.locator('#keyDetectLabel')).toContainText('기본 C키로 시작');
  await expect(page.locator('#keyDisplay')).toHaveText('C (0)');
  await page.selectOption('#keyBaseSelect','A');
  await expect(page.locator('#keyDetectLabel')).toContainText('수동 기준 키 A 사용');
  await expect(page.locator('#keyDisplay')).toHaveText('A (0)');
});
