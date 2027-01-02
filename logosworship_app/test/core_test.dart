import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:logosworship_app/core/console_controller.dart';
import 'package:logosworship_app/core/intro_timeline.dart';
import 'package:logosworship_app/core/key_detector.dart';
import 'package:logosworship_app/core/native_audio_backend.dart';
import 'package:logosworship_app/core/lyrics_section_engine.dart';
import 'package:logosworship_app/core/setlist_models.dart';
import 'package:logosworship_app/core/setlist_storage.dart';

class _ObservedAudio extends SimulatedAudioBackend {
  int polls = 0, trims = 0;
  bool disposed = false;
  final commands = <String>[];
  @override
  void pollEvents() => polls++;
  @override
  void onMemoryPressure() => trims++;
  @override
  void dispose() => disposed = true;
  @override
  void play() {
    commands.add('play');
    super.play();
  }

  @override
  void fadeVocal(double level, Duration duration) {
    commands.add('vocal');
    super.fadeVocal(level, duration);
  }
}

void main() {
  test('WAVE_FORMAT_EXTENSIBLE PCM과 float GUID를 검증한다', () async {
    final path = File(
      'native/audio_engine/build/worship_audio_engine.dll',
    ).absolute.path;
    final audio = NativeFfiAudioBackend.tryOpen(libraryPath: path)!;
    final directory = await Directory.systemTemp.createTemp(
      'logosworship-wave-test-',
    );
    addTearDown(() async {
      audio.dispose();
      await directory.delete(recursive: true);
    });
    for (final (encoding, bits) in [(1, 16), (3, 32)]) {
      final file = File('${directory.path}/extensible-$bits.wav');
      final width = bits ~/ 8;
      final wav = ByteData(68 + width * 16)
        ..setUint32(0, 0x52494646)
        ..setUint32(4, 60 + width * 16, Endian.little)
        ..setUint32(8, 0x57415645)
        ..setUint32(12, 0x666d7420)
        ..setUint32(16, 40, Endian.little)
        ..setUint16(20, 0xfffe, Endian.little)
        ..setUint16(22, 1, Endian.little)
        ..setUint32(24, 48000, Endian.little)
        ..setUint32(28, 48000 * width, Endian.little)
        ..setUint16(32, width, Endian.little)
        ..setUint16(34, bits, Endian.little)
        ..setUint16(36, 22, Endian.little)
        ..setUint16(38, bits, Endian.little)
        ..setUint32(40, 4, Endian.little)
        ..setUint16(44, encoding, Endian.little)
        ..setUint32(60, 0x64617461)
        ..setUint32(64, width * 16, Endian.little);
      final data = wav.buffer.asUint8List();
      data.setRange(46, 60, [
        0,
        0,
        0,
        0,
        16,
        0,
        128,
        0,
        0,
        170,
        0,
        56,
        155,
        113,
      ]);
      await file.writeAsBytes(data);
      final song = SetlistSong(
        id: 'x',
        title: 'X',
        audio: AudioPair(mrPath: file.path),
      );
      expect(audio.readiness(song).ready, true);
      audio.selectSong(song, keepPad: false, vocalLevel: 0);
      audio.renderInterleaved(1);
      audio.pollEvents();
      data[59] = 0;
      final invalid = await File(
        '${directory.path}/invalid-$bits.wav',
      ).writeAsBytes(data);
      expect(
        audio
            .readiness(song.copyWith(audio: AudioPair(mrPath: invalid.path)))
            .ready,
        false,
      );
    }
  }, skip: !Platform.isWindows);
  test('일반 40ms 틱은 구조 알림 없이 갱신하고 재시작 전 보컬을 복원한다', () {
    final backend = _ObservedAudio();
    final controller = ConsoleController(backend, [
      const SetlistSong(
        id: 'a',
        title: 'A',
        startVocal: .35,
        audio: AudioPair(mrPath: 'mr', vocalPath: 'vocal', aligned: true),
      ),
    ]);
    var structural = 0;
    var ticks = 0;
    final subscription = controller.changes.listen((_) => structural++);
    controller.playbackTick.addListener(() => ticks++);
    controller.togglePlay();
    final before = structural;
    controller.advance(const Duration(milliseconds: 40));
    expect(backend.polls, 1);
    expect(controller.playbackTick.value.position, greaterThan(0));
    expect(ticks, 1);
    expect(structural, before);
    controller.panicStop();
    backend.commands.clear();
    controller.togglePlay();
    expect(backend.commands.first, 'vocal');
    expect(backend.commands.last, 'play');
    expect(backend.vocal, .35);
    controller.handleMemoryPressure();
    expect(backend.trims, 1);
    controller.dispose();
    expect(backend.disposed, isTrue);
    subscription.cancel();
  });
  test('QA 음수 예비박, 출력 잠금, 라이브 뮤트 잠금과 현재 곡 탭', () {
    final audio = SimulatedAudioBackend();
    final c = ConsoleController(audio, [
      const SetlistSong(id: 'a', title: 'A', bpm: 60, countIn: true),
    ]);
    addTearDown(c.dispose);
    c.togglePlay();
    c.advance(const Duration(seconds: 1));
    expect((c.countingIn, c.beat, c.pulse), (true, 0, 1));
    final position = c.position;
    c.moveSong(0);
    expect((c.position, c.playing), (position, true));
    audio.outputReady = false;
    c.setPad(true);
    expect((c.padOn, c.state), (false, CueState.blocked));
    c.setChannel(ChannelBus.drums, mute: true);
    c.setMode(ConsoleMode.live);
    c.setChannel(ChannelBus.drums, mute: false);
    expect(c.channels[ChannelBus.drums]!.muted, true);
    c.setChannel(ChannelBus.drums, mute: false, confirmLiveUnmute: true);
    expect(c.channels[ChannelBus.drums]!.muted, false);
  });

  test('가사 싱크가 섹션의 예약과 루프를 보존한다', () {
    final sheet = LyricsSectionEngine.parse(
      '[벌스]\n첫 줄\n[후렴]\n둘째 줄',
      totalBars: 8,
    );
    final c = ConsoleController(SimulatedAudioBackend(), [
      SetlistSong(id: 'a', title: 'A', totalBars: 8, sheet: sheet),
    ]);
    addTearDown(c.dispose);
    c.cueSection(0, repeat: true);
    c.togglePlay();
    c.cueSection(1);
    final synced = LyricsSectionEngine.tapSync(
      sheet,
      1,
      6,
      0,
      moveSectionStart: true,
    );
    c.editSong(c.song.copyWith(sheet: synced));
    expect((c.loopSection, c.queuedSection), (0, 1));
    expect(synced.sections[1].startBar, 6);
    expect(synced.sections[0].endBar, 5);
  });

  test('섹션 마디 예약, 반복 프리코러스, 주석 헤더 및 코드 동기화', () {
    final repeated = LyricsSectionEngine.parse(
      '첫 문단\n\n준비하는 말\n\n되풀이 문장\n\n다른 문단\n\n준비하는 말\n\n되풀이 문장',
      totalBars: 6,
    );
    expect(repeated.sections.map((s) => s.kind), [
      SectionKind.verse,
      SectionKind.preChorus,
      SectionKind.chorus,
      SectionKind.verse,
      SectionKind.preChorus,
      SectionKind.chorus,
    ]);
    final sheet = LyricsSectionEngine.parse(
      '[벌스]\n[G]가사\n엔딩\nG,\nAm-\n후렴 (2회)\n[Em]다음\n[Chorus - 조용히]\n다시\n코러스 x2\n마지막',
      totalBars: 4,
      progression: '| C | D | E | F |',
    );
    expect(sheet.sections.map((s) => (s.startBar, s.endBar)), [
      (1, 1),
      (2, 2),
      (3, 3),
      (4, 4),
    ]);
    expect(
      sheet.lines.map((line) => line.text),
      containsAll(['엔딩', 'G,', 'Am-']),
    );
    expect(sheet.lines.first.chords.first.chord, 'C');
    expect(sheet.lines.last.chords.first.chord, 'F');
    final cramped = LyricsSectionEngine.parse(
      '[벌스]\n첫 줄\n[후렴]\n둘째 줄',
      totalBars: 1,
    );
    expect(cramped.warnings.single, contains('마디 부족'));
    expect(
      cramped.sections.every((s) => s.startBar == 1 && s.endBar == 1),
      true,
    );
    expect(LyricsSectionEngine.transposeChord('G', 1), 'Ab');
    expect(LyricsSectionEngine.transposeChord('C', 1), 'Db');
    expect(LyricsSectionEngine.transposeChord('D', 1), 'Eb');
    expect(LyricsSectionEngine.transposeChord('A', 1), 'Bb');
    expect(LyricsSectionEngine.transposeChord('F', 1), 'Gb');
    expect(LyricsSectionEngine.transposeChord('G', 1, flats: false), 'G#');
  });

  test('정렬되지 않은 AR은 MR 단독 허용, 보컬 드래그와 뮤트는 즉시 적용', () {
    const song = SetlistSong(
      id: 'a',
      title: 'A',
      audio: AudioPair(mrPath: 'mr', arPath: 'ar'),
    );
    final readiness = OfflineReadiness.check(song, (path) => path == 'mr');
    expect(readiness.ready, true);
    expect(readiness.warnings.single, contains('MR 단독'));
    expect(song.audio.hasVocal, false);
    final backend = SimulatedAudioBackend();
    final c = ConsoleController(backend, [
      song.copyWith(
        audio: const AudioPair(mrPath: 'mr', arPath: 'ar', aligned: true),
      ),
    ]);
    addTearDown(c.dispose);
    c.setVocal(.25, fadeDuration: Duration.zero);
    expect((c.vocal, c.state), (.25, CueState.active));
    c.muteBackingKeepPad();
    c.setVocal(.9);
    expect(
      (c.vocalTarget, c.effectiveVocal, c.state),
      (.9, 0, CueState.active),
    );
    c.togglePlay();
    expect(backend.vocal, .9);
  });

  test('JSON 여러 저장 이후 복원하고 손상 데이터에서 안전하게 폴백한다', () async {
    final directory = await Directory.systemTemp.createTemp(
      'logosworship-test',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File.fromUri(directory.uri.resolve('setlist.json'));
    final repository = FileSetlistRepository(file);
    final sheet = LyricsSectionEngine.parse(
      '[벌스]\n[G]테스트\n| G | D |',
      totalBars: 4,
    );
    final original = SetlistSong(
      id: 'a',
      title: 'A',
      bpm: 92,
      totalBars: 4,
      audio: const AudioPair(
        mrPath: 'mr.wav',
        vocalPath: 'voc.wav',
        aligned: true,
        offset: Duration(milliseconds: -120),
      ),
      startVocal: .35,
      trackMapping: const {2: ChannelBus.keys2},
      sheet: sheet,
      countIn: true,
      intro: (startBar: 1, endBar: 1),
      loop: (startBar: 2, endBar: 4),
    );
    final c = ConsoleController(SimulatedAudioBackend(), [
      original,
    ], repository: repository);
    addTearDown(c.dispose);
    c.setChannel(ChannelBus.piano, mute: true, fader: .42, solo: true);
    c.addSong(
      const SetlistSong(
        id: 'b',
        title: 'B',
        source: SongSource.midiBand,
        midiPath: 'song.mid',
        soundFontPath: 'sound.sf2',
      ),
    );
    c.reorder(1, 0);
    await c.flushStorage();
    final restored = (await FileSetlistRepository(file).load())!;
    expect(restored.songs.map((s) => s.id), ['b', 'a']);
    final saved = restored.songs.last;
    expect(
      (saved.startVocal, saved.audio.offset, saved.countIn),
      (.35, const Duration(milliseconds: -120), true),
    );
    expect(saved.trackMapping, original.trackMapping);
    expect(saved.intro, original.intro);
    expect(saved.loop, original.loop);
    expect(saved.sheet.barChart, original.sheet.barChart);
    expect(saved.sheet.lines.single.sectionIndex, 0);
    expect(restored.channels[ChannelBus.piano]!.muted, true);
    expect(restored.channels[ChannelBus.piano]!.fader, .42);
    expect(restored.channels[ChannelBus.piano]!.solo, false);
    final fresh = ConsoleController(
      SimulatedAudioBackend(),
      restored.songs,
      savedChannels: restored.channels,
    );
    addTearDown(fresh.dispose);
    expect(fresh.channels[ChannelBus.piano]!.muted, true);
    await file.writeAsString('{invalid');
    expect(await repository.load(), isNull);
    final memory = InMemorySetlistRepository();
    await memory.save(restored);
    expect((await memory.load())!.songs.first.midiPath, 'song.mid');
  });
  test(
    'selected intro rebases notes and clips the ending; 6/8 uses two pulses',
    () {
      const timeline = IntroTimeline(8, Meter(6, 8));
      final plan = timeline.plan(startBar: 7, bars: 4);
      expect((plan.startBar, plan.endBar, plan.beats), (7, 8, 6));
      final notes = timeline.introNotes(
        const [
          [MidiNote(60, 17, 2), MidiNote(60, 23, 4)],
        ],
        startBar: 7,
        introBeats: 6,
      );
      expect(notes.single.note.beat, 5);
      expect(notes.single.note.durationBeats, 1);
      expect(timeline.countInPlan(true).clicks, [0, 1.5]);
      expect(timeline.loopRange(plan.beats, (startBar: 2, endBar: 2)), (
        start: 9,
        end: 12,
      ));
      expect(timeline.presetRange('last4'), (startBar: 5, endBar: 8));
      expect(timeline.shouldLoop(true), false);
    },
  );
  test('Krumhansl-Schmuckler scores 24 keys and excludes drums', () {
    for (var tonic = 0; tonic < 12; tonic++) {
      for (final mode in KeyMode.values) {
        final profile = mode == KeyMode.major
            ? KeyDetector.major
            : KeyDetector.minor;
        final detected = KeyDetector.detect([
          for (var p = 0; p < 12; p++) MidiNote(60 + tonic + p, 0, profile[p]),
          const MidiNote(66, 0, 5000, channel: 9),
        ])!;
        expect((detected.best.tonic, detected.best.mode), (tonic, mode));
        expect(detected.noteCount, 12);
      }
    }
    expect(KeyDetector.detect(const [MidiNote(60, 0, 1)]), isNull);
  });
  test(
    'mixed headers, chord columns, chord charts, compound meter and tap sync',
    () {
      final sheet = LyricsSectionEngine.parse(
        '[인]\n| G | C |\n(V1):\nG    D/F#\n시작하는 우리\n[Pre]\n[G]여기서 [Cadd9]기다려\n후렴:\n마음을 모아\n브리지\n새로운 길\nInterlude\n| Em7 |\n태그\n함께\nOutro\n| G |',
        totalBars: 16,
        meter: const Meter(6, 8),
      );
      expect(sheet.sections.map((section) => section.kind), SectionKind.values);
      expect(sheet.lines.first.chords.last, (column: 5, chord: 'D/F#'));
      expect(sheet.lines[1].text, '여기서 기다려');
      expect(sheet.lines[1].chords.last.chord, 'Cadd9');
      expect(sheet.chords.first, (bar: 1, beat: 0.0, chord: 'G'));
      expect(LyricsSectionEngine.transposeChord('D/F#', 2), 'E/G#');
      expect(LyricsSectionEngine.transposeChord('Bbmaj7/D', 2), 'Cmaj7/E');
      expect(LyricsSectionEngine.toNashville('D/F#', 'G'), '5/7');
      expect(LyricsSectionEngine.toNashville('F#m7', 'E'), '2m7');
      final grid = LyricsSectionEngine.parseProgression(
        'G - D/F# - Em7 - C',
        8,
        const Meter(4, 4),
      );
      expect(grid.last, (bar: 4, beat: 0.0, chord: 'C'));
      expect(
        LyricsSectionEngine.tapSync(sheet, 0, 5, 1.5).lines.first.beat,
        1.5,
      );
    },
  );
  test('unlabeled paragraphs infer two verses and a recurring chorus', () {
    final sheet = LyricsSectionEngine.parse(
      '첫 문단의 가사\n\n같은 후렴\n\n둘째 문단의 가사\n\n같은 후렴!',
      totalBars: 8,
    );
    expect(sheet.sections.map((section) => section.label), [
      '1절',
      '코러스',
      '2절',
      '코러스',
    ]);
  });
  test(
    'queued jump and repeat operate at pulse boundary; mutes and pad survive transitions',
    () {
      final backend = SimulatedAudioBackend(verifiedAsset: (_) => true);
      final controller = ConsoleController(backend, [
        SetlistSong(
          id: 'a',
          title: 'A',
          bpm: 60,
          totalBars: 4,
          audio: const AudioPair(mrPath: 'a', arPath: 'ar', aligned: true),
          sheet: LyricsSectionEngine.parse('[벌스]\n처음\n[후렴]\n다음', totalBars: 4),
        ),
        const SetlistSong(
          id: 'b',
          title: 'B',
          key: 'A',
          audio: AudioPair(mrPath: 'b', vocalPath: 'voc', aligned: true),
          startVocal: .1,
        ),
      ]);
      addTearDown(controller.dispose);
      expect(controller.allOfflineReady, true);
      controller.setChannel(ChannelBus.drums, mute: true);
      controller.setChannel(ChannelBus.guitar, solo: true, fader: .5);
      controller.setMode(ConsoleMode.live);
      expect(controller.channels[ChannelBus.guitar]!.solo, false);
      controller.setChannel(ChannelBus.guitar, solo: true);
      expect(controller.state, CueState.blocked);
      controller.setPad(true);
      controller.togglePlay();
      controller.setDynamics(Dynamics.medium);
      controller.cueSection(1, repeat: true);
      expect(controller.state, CueState.queued);
      controller.advance(const Duration(milliseconds: 750));
      expect(controller.bar, 1);
      controller.advance(const Duration(milliseconds: 250));
      expect(controller.bar, 3);
      expect(controller.loopSection, 1);
      expect(controller.channelGain(ChannelBus.drums), 0);
      expect(controller.channelGain(ChannelBus.guitar), .25);
      controller.advance(const Duration(seconds: 8));
      expect(controller.bar, 3);
      controller.setVocal(.35);
      controller.advance(const Duration(milliseconds: 850));
      expect(controller.vocal, closeTo(.175, .001));
      controller.muteBackingKeepPad();
      expect(controller.effectiveVocal, 0);
      expect(controller.channelGain(ChannelBus.pad), 1);
      controller.moveSong(1);
      expect(controller.vocal, .1);
      expect(backend.padKey, 'A');
      expect(controller.padOn, true);
      controller.panicStop();
      expect(
        (backend.playing, backend.pad, backend.backingMuted),
        (false, false, true),
      );
      expect(controller.loopSection, isNull);
      controller.togglePlay();
      expect(controller.vocal, .1);
      expect(backend.backingMuted, false);
    },
  );
  test(
    'missing or unaligned assets block readiness; device loss stops output',
    () {
      const song = SetlistSong(
        id: 'a',
        title: 'A',
        audio: AudioPair(mrPath: 'missing', arPath: 'ar'),
      );
      final backend = SimulatedAudioBackend();
      final controller = ConsoleController(backend, [song]);
      addTearDown(controller.dispose);
      expect(controller.readiness.issues, hasLength(1));
      controller.setVocal(.35);
      expect(controller.state, CueState.blocked);
      controller.togglePlay();
      controller.setPad(true);
      backend.outputReady = false;
      controller.advance(const Duration(milliseconds: 40));
      expect(controller.state, CueState.blocked);
      expect(backend.playing, false);
      expect(backend.pad, false);
    },
  );
}
