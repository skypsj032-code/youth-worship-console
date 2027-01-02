import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:logosworship_app/core/console_controller.dart';
import 'package:logosworship_app/core/native_audio_backend.dart';
import 'package:logosworship_app/core/setlist_models.dart';

const rate = 8000;
const dll = 'native/audio_engine/build/worship_audio_engine.dll';

void writeWav(
  File file,
  int Function(int) sample, {
  int sampleRate = rate,
  bool extensible = false,
}) {
  const count = rate * 6;
  final dataOffset = extensible ? 68 : 44;
  final bytes = ByteData(dataOffset + count * 2)
    ..setUint32(0, 0x52494646)
    ..setUint32(4, dataOffset - 8 + count * 2, Endian.little)
    ..setUint32(8, 0x57415645)
    ..setUint32(12, 0x666d7420)
    ..setUint32(16, extensible ? 40 : 16, Endian.little)
    ..setUint16(20, extensible ? 0xfffe : 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, sampleRate, Endian.little)
    ..setUint32(28, sampleRate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(dataOffset - 8, 0x64617461)
    ..setUint32(dataOffset - 4, count * 2, Endian.little);
  if (extensible) {
    bytes
      ..setUint16(36, 22, Endian.little)
      ..setUint16(38, 16, Endian.little)
      ..setUint32(40, 4, Endian.little);
    bytes.buffer.asUint8List().setAll(44, [
      1,
      0,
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
  }
  for (var i = 0; i < count; i++) {
    bytes.setInt16(dataOffset + i * 2, sample(i), Endian.little);
  }
  file.writeAsBytesSync(bytes.buffer.asUint8List());
}

void writeMidi(File file, {bool drums = true}) {
  List<int> u16(int value) => [value >> 8, value & 255];
  List<int> u32(int value) => [...u16(value >> 16), ...u16(value & 65535)];
  List<int> part(int channel, int program, int key) => [
    0, 0xc0 + channel, program,
    0, 0x90 + channel, key, 90,
    0x9e, 0, 0x80 + channel, key, 0, // Note off at tick 3840.
    0, 0xff, 0x2f, 0,
  ];
  final tracks = [
    [
      0, 0xff, 0x51, 3, 7, 161, 32, // 120 BPM
      0x8f, 0, 0xff, 0x51, 3, 15, 66, 64, // 60 BPM at tick 1920
      0, 0xff, 0x58, 4, 3, 2, 24, 8, // 3/4 at the start of bar two
      0, 0xff, 0x2f, 0,
    ],
    if (drums) part(9, 0, 38),
    part(1, 32, 43),
    part(2, 24, 50),
    part(0, 0, 60),
    part(3, 8, 64),
    part(4, 88, 67),
  ];
  file.writeAsBytesSync([
    0x4d,
    0x54,
    0x68,
    0x64,
    ...u32(6),
    ...u16(1),
    ...u16(tracks.length),
    ...u16(480),
    for (final track in tracks) ...[
      0x4d,
      0x54,
      0x72,
      0x6b,
      ...u32(track.length),
      ...track,
    ],
  ]);
}

Map<ChannelBus, ChannelState> onlyBuses(Set<ChannelBus> enabled) => {
  for (final bus in ChannelBus.values)
    bus: ChannelState(muted: !enabled.contains(bus)),
};

bool audible(List<double> samples) => samples.any((sample) => sample != 0);

void main() {
  late Directory directory;
  late File mr, vocal, second;
  late SetlistSong song, band;
  NativeFfiAudioBackend engine({double smoothing = .02}) {
    final backend = NativeFfiAudioBackend.tryOpen(
      sampleRate: rate,
      libraryPath: File(dll).absolute.path,
      sliderSmoothingSeconds: smoothing,
    );
    expect(
      backend,
      isNotNull,
      reason: 'Windows MSVC DLL and current C ABI required',
    );
    addTearDown(backend!.dispose);
    return backend;
  }

  setUp(() {
    directory = Directory.systemTemp.createTempSync('logosworship-ffi-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final midi = File('${directory.path}/밴드.mid');
    writeMidi(midi);
    band = SetlistSong(
      id: 'c',
      title: '밴드',
      key: 'C',
      bpm: 120,
      totalBars: 3,
      source: SongSource.midiBand,
      midiPath: midi.path,
      sheet: const LyricSheet(
        sections: [SongSection(SectionKind.chorus, '후렴', 2, 2)],
      ),
    );
    mr = File('${directory.path}/mr.wav');
    vocal = File('${directory.path}/vocal.wav');
    second = File('${directory.path}/음원.wav');
    int wave(int frame) => (frame % 31 - 15) * 400;
    writeWav(mr, wave);
    writeWav(vocal, (frame) => -wave(frame));
    writeWav(second, (_) => 6000);
    song = SetlistSong(
      id: 'a',
      title: 'A',
      bpm: 240,
      totalBars: 6,
      audio: AudioPair(mrPath: mr.path, vocalPath: vocal.path, aligned: true),
      sheet: const LyricSheet(
        sections: [SongSection(SectionKind.chorus, '후렴', 1, 1)],
      ),
    );
  });

  test('MR과 역위상 보컬은 섹션을 열 번 반복해도 상쇄된다', () {
    final audio = engine();
    expect(audio.readiness(song).ready, isTrue);
    audio.selectSong(song, keepPad: false, vocalLevel: 1);
    audio.queueSection(0, loop: true, applyBeat: 0, token: 42);
    audio.play();
    final result = audio.renderInterleaved(rate * 10 + 101);
    expect(result.every((value) => value == 0), isTrue);
    audio.pollEvents();
    expect(audio.appliedSectionToken, 42);
    expect(audio.readState().songFrame, 101);
  }, skip: !Platform.isWindows);

  test('보컬 1.7초 페이드와 20ms 스무딩, 0ms 적용을 구분한다', () {
    final audio = engine();
    audio.selectSong(song, keepPad: false, vocalLevel: 0);
    audio.play();
    audio.fadeVocal(1, const Duration(milliseconds: 1700));
    audio.renderInterleaved(6800);
    expect(audio.readState().vocalGain, closeTo(.5, .002));
    audio.renderInterleaved(6800);
    expect(audio.readState().vocalGain, 1);
    audio.fadeVocal(.35, Duration.zero);
    audio.renderInterleaved(80);
    expect(audio.readState().vocalGain, closeTo(.675, .002));
    audio.renderInterleaved(80);
    expect(audio.readState().vocalGain, closeTo(.35, .002));

    final immediate = engine(smoothing: 0);
    immediate.selectSong(song, keepPad: false, vocalLevel: 0);
    immediate.play();
    immediate.fadeVocal(.35, Duration.zero);
    immediate.renderInterleaved(1);
    expect(immediate.readState().vocalGain, closeTo(.35, .00001));
  }, skip: !Platform.isWindows);

  test('재생 전 단독 패드와 키 변환', () {
    final audio = engine();
    expect(
      [keyToPadMidi('G'), keyToPadMidi('Bb'), keyToPadMidi('F#m')],
      [55, 58, 54],
    );
    audio.setPad(true, 'G');
    expect(audio.renderInterleaved(512).any((sample) => sample != 0), isTrue);
    expect(audio.readState().playing, isFalse);
    expect(audio.readState().padOn, isTrue);
  }, skip: !Platform.isWindows);

  test('라이브 곡 전환은 패드 유지, WAV 폐기, 밴드 전환을 지원한다', () {
    final audio = engine();
    final c = ConsoleController(audio, [
      song,
      SetlistSong(
        id: 'b',
        title: 'B',
        key: 'A',
        audio: AudioPair(mrPath: second.path),
      ),
      band,
    ]);
    addTearDown(c.dispose);
    c.setMode(ConsoleMode.live);
    c.setPad(true);
    c.togglePlay();
    audio.renderInterleaved(1024);
    c.moveSong(1);
    audio.renderInterleaved(512);
    expect(c.song.id, 'b');
    expect(audio.hasBand, isFalse);
    expect(audio.readState().padOn, isTrue);
    expect(audio.readState().playing, isTrue);
    expect(audio.reclaimRetired(), 1);
    final before = audio.readState();
    c.moveSong(1);
    expect(audio.readState().outputFrame, before.outputFrame);
    expect(audible(audio.renderInterleaved(512)), isTrue);
    expect(c.song.source, SongSource.midiBand);
    expect(audio.hasBand, isTrue);
    expect(audio.readState().playing, isTrue);
    expect(audio.readState().padGeneration, greaterThan(before.padGeneration));
    expect(audio.readState().padOn, isTrue);
    expect(audio.reclaimRetired(), 0);
    c.handleMemoryPressure();
    expect(audio.reclaimRetired(), 0);
    c.moveSong(-1);
    expect(audible(audio.renderInterleaved(512)), isTrue);
    expect(c.song.id, 'b');
    expect(audio.hasBand, isFalse);
    expect(audio.readState().padOn, isTrue);
    expect(audio.readState().playing, isTrue);
  }, skip: !Platform.isWindows);

  test('반주 뮤트는 패드를 남기고 긴급 정지는 즉시 정확한 0을 출력한다', () {
    final audio = engine();
    audio.selectSong(song, keepPad: false, vocalLevel: 0);
    audio.setPad(true, 'G');
    audio.play();
    audio.renderInterleaved(512);
    audio.muteBackingKeepPad();
    expect(audio.renderInterleaved(512).any((sample) => sample != 0), isTrue);
    audio.panicStop();
    expect(audio.renderInterleaved(32).every((sample) => sample == 0), isTrue);
    expect(audio.readState().padOn, isFalse);
  }, skip: !Platform.isWindows);

  test('라우트 손실은 잠그고 확인 후 명시적 재생까지 무음이다', () {
    final audio = engine();
    audio.selectSong(song, keepPad: false, vocalLevel: 0);
    audio.play();
    audio.renderInterleaved(256);
    audio.simulateRouteLost();
    expect(audio.outputReady, isFalse);
    expect(audio.renderInterleaved(64).every((sample) => sample == 0), isTrue);
    expect(audio.confirmRoute(), isTrue);
    expect(audio.renderInterleaved(64).every((sample) => sample == 0), isTrue);
    audio.play();
    expect(audio.renderInterleaved(256).any((sample) => sample != 0), isTrue);
  }, skip: !Platform.isWindows);

  test('수동 뮤트가 패드 프리셋에 우선하고 라이브 Solo는 전달되지 않는다', () {
    final audio = engine();
    audio.setPad(true, 'G');
    final channels = {
      for (final bus in ChannelBus.values) bus: const ChannelState(),
      ChannelBus.pad: const ChannelState(muted: true),
    };
    audio.setBusStates(channels, Dynamics.full);
    expect(audio.renderInterleaved(512).every((sample) => sample == 0), isTrue);
    channels[ChannelBus.pad] = const ChannelState(fader: .5);
    channels[ChannelBus.drums] = const ChannelState(solo: true);
    audio.setBusStates(channels, Dynamics.full);
    expect(audio.renderInterleaved(512).every((sample) => sample == 0), isTrue);
    audio.setLiveMode(true);
    audio.setBusStates(channels, Dynamics.padOnly);
    expect(audio.renderInterleaved(512).any((sample) => sample != 0), isTrue);
  }, skip: !Platform.isWindows);

  test('실 DLL의 6버스와 수동 매핑을 확인하고 드럼만 뮤트한다', () {
    NativeFfiAudioBackend player(Set<ChannelBus> buses) {
      final audio = engine();
      audio.selectSong(band, keepPad: false, vocalLevel: 0);
      audio.setBusStates(onlyBuses(buses), Dynamics.full);
      audio.play();
      return audio;
    }

    final tracks = [
      ChannelBus.drums,
      ChannelBus.bass,
      ChannelBus.guitar,
      ChannelBus.piano,
      ChannelBus.keys2,
      ChannelBus.pad,
    ];
    final full = player(tracks.toSet());
    for (final (i, bus) in tracks.indexed) {
      expect(full.bandBusForTrack(i + 1), bus);
      expect(
        audible(player({bus}).renderInterleaved(256)),
        isTrue,
        reason: bus.name,
      );
    }
    final all = full.renderInterleaved(256);
    final withoutDrums = player(tracks.skip(1).toSet()).renderInterleaved(256);
    final drums = player({ChannelBus.drums}).renderInterleaved(256);
    for (var i = 0; i < all.length; i++) {
      expect(all[i], closeTo(withoutDrums[i] + drums[i], 1e-6));
    }

    final mapped = engine();
    mapped.selectSong(
      band.copyWith(trackMapping: {4: ChannelBus.keys2}),
      keepPad: false,
      vocalLevel: 0,
    );
    expect(mapped.bandBusForTrack(4), ChannelBus.keys2);
    mapped.setBusStates(onlyBuses({ChannelBus.piano}), Dynamics.full);
    mapped.play();
    expect(audible(mapped.renderInterleaved(256)), isFalse);
  }, skip: !Platform.isWindows);

  test('재생 중 키업은 선율을 이조하고 드럼 PCM은 그대로 둔다', () {
    NativeFfiAudioBackend player(ChannelBus bus) {
      final audio = engine();
      audio.selectSong(band, keepPad: false, vocalLevel: 0);
      audio.setBusStates(onlyBuses({bus}), Dynamics.full);
      audio.play();
      audio.renderInterleaved(256);
      return audio;
    }

    final drums = player(ChannelBus.drums);
    final drumReference = player(ChannelBus.drums);
    final piano = player(ChannelBus.piano);
    final pianoReference = player(ChannelBus.piano);
    drums.setTranspose(5);
    piano.setTranspose(5);
    expect(drums.renderInterleaved(256), drumReference.renderInterleaved(256));
    final shifted = piano.renderInterleaved(256);
    expect(audible(shifted), isTrue);
    expect(shifted, isNot(pianoReference.renderInterleaved(256)));
    piano.panicStop();
    expect(piano.renderInterleaved(1), [0, 0]);
  }, skip: !Platform.isWindows);

  test('상승 전환의 심벌 빌드업은 박자 경계와 드럼 뮤트를 따른다', () {
    final midi = File('${directory.path}/no-drums.mid');
    writeMidi(midi, drums: false);
    List<double> transition(Dynamics from, Dynamics to, {bool muted = false}) {
      final audio = engine();
      final c = ConsoleController(audio, [band.copyWith(midiPath: midi.path)]);
      addTearDown(c.dispose);
      for (final bus in ChannelBus.values) {
        c.setChannel(bus, mute: muted || bus != ChannelBus.drums);
      }
      c.setDynamics(from);
      c.togglePlay();
      c.setDynamics(to);
      expect(audible(audio.renderInterleaved(256)), isFalse);
      c.advance(const Duration(milliseconds: 500));
      expect(c.dynamics, to);
      final result = audio.renderInterleaved(256);
      c.panicStop();
      expect(audio.renderInterleaved(1), [0, 0]);
      return result;
    }

    expect(audible(transition(Dynamics.padOnly, Dynamics.keysAndPad)), isFalse);
    expect(audible(transition(Dynamics.keysAndPad, Dynamics.medium)), isTrue);
    expect(audible(transition(Dynamics.medium, Dynamics.full)), isTrue);
    expect(audible(transition(Dynamics.full, Dynamics.medium)), isFalse);
    expect(
      audible(transition(Dynamics.padOnly, Dynamics.full, muted: true)),
      isFalse,
    );
  }, skip: !Platform.isWindows);

  test('MIDI 마커는 템포와 박자표 변경을 반영해 네이티브에서 반복한다', () {
    final audio = engine();
    audio.selectSong(band, keepPad: false, vocalLevel: 0);
    audio.queueSection(0, loop: true, applyBeat: 0, token: 2);
    audio.play();
    audio.renderInterleaved(rate * 3 + 101);
    audio.pollEvents();
    expect(audio.appliedSectionToken, 2);
    expect(audio.readState().songFrame, rate * 2 + 101);
  }, skip: !Platform.isWindows);

  test('SF2는 선택 사항이고 손상된 MIDI는 기존 재생을 보존한다', () {
    final audio = engine();
    expect(audio.readiness(band).ready, isTrue);
    expect(audio.readiness(band).warnings, isEmpty);
    final missingSf2 = band.copyWith(
      soundFontPath: '${directory.path}/missing.sf2',
    );
    expect(audio.readiness(missingSf2).ready, isTrue);
    expect(audio.readiness(missingSf2).warnings, hasLength(1));
    final corrupt = File('${directory.path}/bad.mid')..writeAsBytesSync([0, 1]);
    final bad = band.copyWith(midiPath: corrupt.path);
    audio.selectSong(band, keepPad: false, vocalLevel: 0);
    audio.setPad(true, 'C');
    audio.play();
    audio.renderInterleaved(256);
    expect(audio.readiness(bad).ready, isFalse);
    expect(
      () => audio.selectSong(bad, keepPad: true, vocalLevel: 0),
      throwsA(isA<AudioBackendException>()),
    );
    audio.renderInterleaved(256);
    expect(audio.readState().songFrame, 512);
    expect(audio.readState().padOn, isTrue);
  }, skip: !Platform.isWindows);

  test('실 DLL이 WAVE_FORMAT_EXTENSIBLE PCM을 재생한다', () {
    final audio = engine();
    writeWav(second, (_) => 4000, extensible: true);
    final wav = song.copyWith(audio: AudioPair(mrPath: second.path));
    expect(audio.readiness(wav).ready, isTrue);
    audio.selectSong(wav, keepPad: false, vocalLevel: 0);
    audio.play();
    expect(audible(audio.renderInterleaved(256)), isTrue);
    expect(audio.hasBand, isFalse);
  }, skip: !Platform.isWindows);

  test('샘플레이트 불일치와 손상된 곡을 차단하고 패드를 보존한다', () {
    final audio = engine();
    writeWav(second, (_) => 0, sampleRate: 48000);
    final invalid = song.copyWith(audio: AudioPair(mrPath: second.path));
    expect(audio.readiness(invalid).ready, isFalse);
    second.writeAsBytesSync([0, 1]);
    audio.selectSong(song, keepPad: false, vocalLevel: 0);
    audio.play();
    audio.setPad(true, 'G');
    audio.renderInterleaved(128);
    expect(
      () => audio.selectSong(invalid, keepPad: true, vocalLevel: 0),
      throwsA(isA<AudioBackendException>()),
    );
    audio.renderInterleaved(128);
    expect(audio.readState().playing, isTrue);
    expect(audio.readState().padOn, isTrue);
  }, skip: !Platform.isWindows);
}
