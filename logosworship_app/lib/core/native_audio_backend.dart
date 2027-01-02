import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'console_controller.dart';
import 'intro_timeline.dart';
import 'midi_parser.dart';
import 'setlist_models.dart';

final class _Section extends Struct {
  @Uint64()
  external int start;
  @Uint64()
  external int end;
}

final class _State extends Struct {
  @Uint64()
  external int outputFrame;
  @Uint64()
  external int songFrame;
  @Uint64()
  external int routeRevision;
  @Uint64()
  external int padGeneration;
  @Uint32()
  external int playing;
  @Uint32()
  external int routeLocked;
  @Uint32()
  external int padOn;
  @Float()
  external double vocalGain;
}

final class _Event extends Struct {
  @Uint64()
  external int outputFrame;
  @Uint64()
  external int songFrame;
  @Uint64()
  external int token;
  @Uint32()
  external int type;
  @Uint32()
  external int reserved;
}

final class _Bus extends Struct {
  @Float()
  external double fader;
  @Float()
  external double preset;
  @Uint32()
  external int muted;
  @Uint32()
  external int solo;
}

final class _BandHandle extends Opaque {}

typedef _Band = Pointer<_BandHandle>;
typedef _Engine = Pointer<Void>;

final class _BandInfo extends Struct {
  @Uint64()
  external int totalFrames;
  @Uint32()
  external int trackCount;
  @Uint32()
  external int noteCount;
  @Uint32()
  external int tempoChanges;
  @Uint32()
  external int meterChanges;
  @Uint32()
  external int activeVoices;
  @Uint32()
  external int polyphonyLimit;
  @Uint32()
  external int numerator;
  @Uint32()
  external int denominator;
  @Float()
  external double initialBpm;
  @Int32()
  external int transpose;
}

class _Bindings {
  _Bindings(this.dll) {
    // Resolve the full ABI before creating an engine.
    alloc;
    free;
    create;
    destroy;
    open;
    stage;
    reclaim;
    play;
    pause;
    seek;
    queue;
    cancel;
    vocal;
    immediate;
    pad;
    bus;
    live;
    mute;
    panic;
    routeLost;
    confirm;
    render;
    poll;
    state;
  }
  final DynamicLibrary dll;
  late final supportsBand = [
    'lw_band_create',
    'lw_band_destroy',
    'lw_band_attach',
    'lw_band_load_midi',
    'lw_band_set_track_bus',
    'lw_band_get_track_bus',
    'lw_band_set_transpose',
    'lw_band_set_humanize',
    'lw_band_trigger_buildup',
    'lw_band_set_polyphony_limit',
    'lw_band_get_info',
  ].every(dll.providesSymbol);

  late final bandCreate = dll
      .lookupFunction<_Band Function(Uint32), _Band Function(int)>(
        'lw_band_create',
      );
  late final bandDestroy = dll
      .lookupFunction<Void Function(_Band), void Function(_Band)>(
        'lw_band_destroy',
      );
  late final bandAttach = dll
      .lookupFunction<
        Int32 Function(_Engine, _Band),
        int Function(_Engine, _Band)
      >('lw_band_attach');
  late final bandLoad = dll
      .lookupFunction<
        Int32 Function(_Band, Pointer<Uint8>),
        int Function(_Band, Pointer<Uint8>)
      >('lw_band_load_midi');
  late final bandSetBus = dll
      .lookupFunction<
        Int32 Function(_Band, Uint32, Uint32),
        int Function(_Band, int, int)
      >('lw_band_set_track_bus');
  late final bandGetBus = dll
      .lookupFunction<
        Int32 Function(_Band, Uint32, Pointer<Uint32>),
        int Function(_Band, int, Pointer<Uint32>)
      >('lw_band_get_track_bus');
  late final bandTranspose = dll
      .lookupFunction<Int32 Function(_Band, Int32), int Function(_Band, int)>(
        'lw_band_set_transpose',
      );
  late final bandHumanize = dll
      .lookupFunction<Int32 Function(_Band, Uint32), int Function(_Band, int)>(
        'lw_band_set_humanize',
      );
  late final bandBuildup = dll
      .lookupFunction<
        Int32 Function(_Band, Float),
        int Function(_Band, double)
      >('lw_band_trigger_buildup');
  late final bandPolyphony = dll
      .lookupFunction<Int32 Function(_Band, Uint32), int Function(_Band, int)>(
        'lw_band_set_polyphony_limit',
      );
  late final bandInfo = dll
      .lookupFunction<
        Int32 Function(_Band, Pointer<_BandInfo>),
        int Function(_Band, Pointer<_BandInfo>)
      >('lw_band_get_info');

  late final alloc = dll
      .lookupFunction<
        Pointer<Void> Function(Uint64),
        Pointer<Void> Function(int)
      >('lw_alloc');
  late final free = dll
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('lw_free');
  late final create = dll
      .lookupFunction<_Engine Function(), _Engine Function()>(
        'lw_engine_create',
      );
  late final destroy = dll
      .lookupFunction<Void Function(_Engine), void Function(_Engine)>(
        'lw_engine_destroy',
      );
  late final open = dll
      .lookupFunction<
        Int32 Function(_Engine, Uint32),
        int Function(_Engine, int)
      >('lw_engine_open');
  late final stage = dll
      .lookupFunction<
        Int32 Function(
          _Engine,
          Pointer<Uint8>,
          Pointer<Uint8>,
          Int64,
          Pointer<_Section>,
          Uint32,
          Uint64,
          Float,
          Uint32,
          Int32,
          Float,
          Uint64,
        ),
        int Function(
          _Engine,
          Pointer<Uint8>,
          Pointer<Uint8>,
          int,
          Pointer<_Section>,
          int,
          int,
          double,
          int,
          int,
          double,
          int,
        )
      >('lw_engine_stage_wav_pair');
  late final reclaim = dll
      .lookupFunction<Uint32 Function(_Engine), int Function(_Engine)>(
        'lw_engine_reclaim_retired',
      );
  late final play = dll
      .lookupFunction<Int32 Function(_Engine), int Function(_Engine)>(
        'lw_engine_play',
      );
  late final pause = dll
      .lookupFunction<Int32 Function(_Engine), int Function(_Engine)>(
        'lw_engine_pause',
      );
  late final seek = dll
      .lookupFunction<
        Int32 Function(_Engine, Uint64),
        int Function(_Engine, int)
      >('lw_engine_seek_frame');
  late final queue = dll
      .lookupFunction<
        Int32 Function(_Engine, Uint32, Uint32, Uint64, Uint64),
        int Function(_Engine, int, int, int, int)
      >('lw_engine_queue_section');
  late final cancel = dll
      .lookupFunction<
        Int32 Function(_Engine, Uint64),
        int Function(_Engine, int)
      >('lw_engine_cancel_transition');
  late final vocal = dll
      .lookupFunction<
        Int32 Function(_Engine, Float, Float),
        int Function(_Engine, double, double)
      >('lw_engine_set_vocal_level');
  late final immediate = dll
      .lookupFunction<
        Int32 Function(_Engine, Float, Float),
        int Function(_Engine, double, double)
      >('lw_engine_set_vocal_level_immediate');
  late final pad = dll
      .lookupFunction<
        Int32 Function(_Engine, Uint32, Int32, Float),
        int Function(_Engine, int, int, double)
      >('lw_engine_set_pad');
  late final bus = dll
      .lookupFunction<
        Int32 Function(_Engine, Uint32, _Bus),
        int Function(_Engine, int, _Bus)
      >('lw_engine_set_bus');
  late final live = dll
      .lookupFunction<
        Int32 Function(_Engine, Uint32),
        int Function(_Engine, int)
      >('lw_engine_set_live_mode');
  late final mute = dll
      .lookupFunction<
        Int32 Function(_Engine, Uint32),
        int Function(_Engine, int)
      >('lw_engine_mute_backing_keep_pad');
  late final panic = dll
      .lookupFunction<Void Function(_Engine), void Function(_Engine)>(
        'lw_engine_panic_stop',
      );
  late final routeLost = dll
      .lookupFunction<Void Function(_Engine), void Function(_Engine)>(
        'lw_engine_notify_route_lost',
      );
  late final confirm = dll
      .lookupFunction<
        Int32 Function(_Engine, Uint64),
        int Function(_Engine, int)
      >('lw_engine_confirm_route');
  late final render = dll
      .lookupFunction<
        Void Function(_Engine, Pointer<Float>, Uint32),
        void Function(_Engine, Pointer<Float>, int)
      >('lw_engine_render_interleaved');
  late final poll = dll
      .lookupFunction<
        Int32 Function(_Engine, Pointer<_Event>),
        int Function(_Engine, Pointer<_Event>)
      >('lw_engine_poll_event');
  late final state = dll
      .lookupFunction<
        Int32 Function(_Engine, Pointer<_State>),
        int Function(_Engine, Pointer<_State>)
      >('lw_engine_get_state');
}

class NativeEngineState {
  const NativeEngineState({
    required this.outputFrame,
    required this.songFrame,
    required this.routeRevision,
    required this.padGeneration,
    required this.playing,
    required this.routeLocked,
    required this.padOn,
    required this.vocalGain,
  });

  final int outputFrame, songFrame, routeRevision, padGeneration;
  final bool playing, routeLocked, padOn;
  final double vocalGain;
}

int keyToPadMidi(String key) {
  final match = RegExp(r'^([A-Ga-g])([#b♯♭]?)').firstMatch(key.trim());
  if (match == null) return 48;
  const notes = {'C': 0, 'D': 2, 'E': 4, 'F': 5, 'G': 7, 'A': 9, 'B': 11};
  final root = notes[match[1]!.toUpperCase()]!;
  final accidental = switch (match[2]) {
    '#' || '♯' => 1,
    'b' || '♭' => -1,
    _ => 0,
  };
  return 48 + (root + accidental) % 12;
}

/// Reads RIFF metadata only. The native streaming decoder owns sample data.
({int rate, int frames})? _wav(String path) {
  if (path.trim().isEmpty || path.contains('\u0000')) return null;
  RandomAccessFile? file;
  try {
    final input = file = File(path).openSync();
    ByteData read(int bytes) {
      final data = input.readSync(bytes);
      if (data.length != bytes) throw const FormatException();
      return ByteData.sublistView(data);
    }

    final header = read(12);
    if (header.getUint32(0) != 0x52494646 ||
        header.getUint32(8) != 0x57415645) {
      return null;
    }
    final end = header.getUint32(4, Endian.little) + 8;
    if (end > input.lengthSync()) return null;
    int? rate, alignment, dataBytes;
    var offset = 12;
    while (offset + 8 <= end && (rate == null || dataBytes == null)) {
      input.setPositionSync(offset);
      final chunk = read(8);
      final id = chunk.getUint32(0);
      final size = chunk.getUint32(4, Endian.little);
      final next = offset + 8 + size;
      if (next > end) return null;
      if (id == 0x666d7420 && rate == null) {
        if (size < 16) return null;
        final format = read(16);
        var encoding = format.getUint16(0, Endian.little);
        final channels = format.getUint16(2, Endian.little);
        final bits = format.getUint16(14, Endian.little);
        alignment = format.getUint16(12, Endian.little);
        if (encoding == 0xfffe) {
          if (size < 40) return null;
          final extension = read(24);
          if (extension.getUint16(0, Endian.little) < 22 ||
              extension.getUint16(2, Endian.little) != bits) {
            return null;
          }
          const tail = [0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113];
          for (var i = 0; i < tail.length; i++) {
            if (extension.getUint8(10 + i) != tail[i]) return null;
          }
          encoding = extension.getUint16(8, Endian.little);
        }
        if ((channels != 1 && channels != 2) ||
            !(encoding == 1 && (bits == 16 || bits == 24) ||
                encoding == 3 && bits == 32) ||
            alignment != channels * (bits ~/ 8)) {
          return null;
        }
        rate = format.getUint32(4, Endian.little);
      } else if (id == 0x64617461) {
        dataBytes ??= size;
      }
      offset = next + (size.isOdd ? 1 : 0);
    }
    if (rate == null ||
        rate == 0 ||
        alignment == null ||
        dataBytes == null ||
        dataBytes == 0 ||
        dataBytes % alignment != 0) {
      return null;
    }
    return (rate: rate, frames: dataBytes ~/ alignment);
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  } finally {
    file?.closeSync();
  }
}

// Keep only transport metadata from the Dart analysis. Native owns the notes.
class _MidiTiming {
  _MidiTiming(MidiAnalysis midi)
    : ppq = midi.ticksPerQuarter,
      trackCount = midi.trackNames.length,
      tempos = midi.tempos,
      meters = midi.timeSignatures;

  final int ppq, trackCount;
  final List<MidiTempo> tempos;
  final List<MidiTimeSignature> meters;

  int frameAt(double nominalBeat, Meter meter, int sampleRate) {
    // Console positions use the setlist meter. Translate bar boundaries and
    // intra-bar offsets onto the MIDI meter map before applying the tempos.
    final tick = _tickAtBar(nominalBeat / meter.barBeats);
    var elapsed = 0.0;
    for (var i = 0; i < tempos.length; i++) {
      final mark = tempos[i];
      final next = i + 1 < tempos.length ? tempos[i + 1].tick : tick;
      if (tick <= mark.tick) break;
      final end = tick < next ? tick : next;
      elapsed += (end - mark.tick) * mark.microsecondsPerQuarter;
    }
    return (elapsed * sampleRate / (ppq * 1000000)).floor();
  }

  double _tickAtBar(double bars) {
    for (var i = 0; i < meters.length; i++) {
      final mark = meters[i];
      final ticksPerBar = mark.meter.barBeats * ppq;
      if (i + 1 == meters.length) return mark.tick + bars * ticksPerBar;
      final next = meters[i + 1].tick;
      final span = next - mark.tick;
      final barCount = (span / ticksPerBar).ceil();
      if (bars < barCount) {
        final completeBars = bars.floor();
        final start = completeBars * ticksPerBar;
        final remaining = span - start;
        final width = remaining < ticksPerBar ? remaining : ticksPerBar;
        return mark.tick + start + (bars - completeBars) * width;
      }
      bars -= barCount;
    }
    return 0;
  }
}

/// Single control isolate. Windows exposes a pull renderer for integration
/// and tests; device output adapters are wired separately.
class NativeFfiAudioBackend
    implements WorshipAudioBackend, RenderedSectionBackend {
  NativeFfiAudioBackend._(
    this._api,
    this._engine,
    this.sampleRate,
    this.sliderSmoothingSeconds,
  );
  final _Bindings _api;
  final _Engine _engine;
  final int sampleRate;
  final double sliderSmoothingSeconds;
  Pointer<_State> _state = nullptr;
  Pointer<_Event> _event = nullptr;
  Pointer<_Bus> _bus = nullptr;
  Pointer<Float> _render = nullptr;
  static const _renderFrames = 4096;
  bool _disposed = false;
  SetlistSong? _song;
  _Band _band = nullptr;
  _MidiTiming? _timing;
  ({String path, int size, DateTime modified, _MidiTiming timing})? _midiCache;

  bool get hasBand => _band != nullptr;

  ChannelBus? bandBusForTrack(int track) {
    if (!hasBand || track < 0 || track > 0xffffffff) return null;
    final value = _allocate(sizeOf<Uint32>()).cast<Uint32>();
    try {
      if (_api.bandGetBus(_band, track, value) != 0) return null;
      return ChannelBus.values[value.value];
    } finally {
      _api.free(value.cast());
    }
  }

  void setBandHumanize(bool enabled) {
    if (hasBand) _check(_api.bandHumanize(_band, enabled ? 1 : 0), '휴머나이즈');
  }

  void setBandPolyphonyLimit(int voices) {
    RangeError.checkValueInInterval(voices, 8, 64, 'voices');
    if (hasBand) _check(_api.bandPolyphony(_band, voices), '동시 발음수');
  }

  int _frames = 0, _songToken = 0;
  int? _pendingSwap;
  bool _restage = false;
  bool _keepPad = false;
  double _vocalTarget = 0;
  bool _live = false;
  int? _appliedSectionToken;
  @override
  int? get appliedSectionToken => _appliedSectionToken;
  @override
  bool get rendersSections => _frames > 0;

  static NativeFfiAudioBackend? tryOpen({
    int sampleRate = 48000,
    String? libraryPath,
    double sliderSmoothingSeconds = .02,
  }) {
    if (!sliderSmoothingSeconds.isFinite ||
        sliderSmoothingSeconds < 0 ||
        sliderSmoothingSeconds > .5 ||
        sampleRate <= 0 ||
        sampleRate > 0xffffffff) {
      return null;
    }
    if (libraryPath == null &&
        !Platform.isWindows &&
        !Platform.isAndroid &&
        !Platform.isIOS) {
      return null;
    }
    NativeFfiAudioBackend? backend;
    try {
      final library = libraryPath != null
          ? DynamicLibrary.open(libraryPath)
          : Platform.isIOS
          ? DynamicLibrary.process()
          : DynamicLibrary.open(
              Platform.isAndroid
                  ? 'libworship_audio_engine.so'
                  : 'worship_audio_engine.dll',
            );
      final api = _Bindings(library);
      final engine = api.create();
      if (engine == nullptr) return null;
      backend = NativeFfiAudioBackend._(
        api,
        engine,
        sampleRate,
        sliderSmoothingSeconds,
      );
      backend._check(api.open(engine, sampleRate), '엔진 열기');
      backend._state = backend._allocate(sizeOf<_State>()).cast();
      backend._event = backend._allocate(sizeOf<_Event>()).cast();
      backend._bus = backend._allocate(sizeOf<_Bus>()).cast();
      backend._render = backend
          ._allocate(sizeOf<Float>() * _renderFrames * 2)
          .cast();
      return backend;
    } on ArgumentError {
      backend?.dispose();
      return null;
    } on AudioBackendException {
      backend?.dispose();
      return null;
    }
  }

  Pointer<Void> _allocate(int bytes) {
    final pointer = _api.alloc(bytes);
    if (pointer == nullptr) throw const AudioBackendException('오디오 메모리 할당 실패');
    return pointer;
  }

  Pointer<Uint8> _path(String? path) {
    if (path == null) return nullptr;
    final bytes = utf8.encode(path);
    final pointer = _allocate(bytes.length + 1).cast<Uint8>();
    pointer.asTypedList(bytes.length).setAll(0, bytes);
    return pointer;
  }

  void _check(int code, String action) {
    if (code != 0) throw AudioBackendException('$action 실패 (LW $code)');
  }

  @override
  bool get simulated => false;
  @override
  bool get outputReady => !_disposed && !readState().routeLocked;
  @override
  String get outputLabel => '네이티브 · PCM 렌더';
  @override
  bool get wakeLock => false;
  @override
  bool get doNotDisturb => false;
  @override
  void keepScreenOn(bool value) {}

  _MidiTiming _readMidi(SetlistSong song) {
    if (!_api.supportsBand) throw const AudioBackendException('밴드 엔진 미연결');
    final path = song.midiPath;
    if (path.trim().isEmpty || path.contains('\u0000')) {
      throw const AudioBackendException('MIDI 파일을 지정하세요');
    }
    final file = File(path);
    try {
      final stat = file.statSync();
      if (stat.type != FileSystemEntityType.file) {
        throw const AudioBackendException('MIDI 파일을 찾을 수 없습니다');
      }
      // The native parser has a stricter 8 MiB input bound.
      const limit = 8 * 1024 * 1024;
      if (stat.size > limit) throw const FormatException();
      final cache = _midiCache;
      late final _MidiTiming timing;
      if (cache != null &&
          cache.path == path &&
          cache.size == stat.size &&
          cache.modified == stat.modified) {
        timing = cache.timing;
      } else {
        final input = file.openSync();
        try {
          final bytes = input.readSync(stat.size + 1);
          if (bytes.length != stat.size) throw const FormatException();
          final midi = MidiParser.parse(bytes);
          if (midi.notes.isEmpty || midi.trackNames.length > 256) {
            throw const FormatException();
          }
          timing = _MidiTiming(midi);
        } finally {
          input.closeSync();
        }
        _midiCache = (
          path: path,
          size: stat.size,
          modified: stat.modified,
          timing: timing,
        );
      }
      if (song.trackMapping.keys.any(
        (track) => track < 0 || track >= timing.trackCount,
      )) {
        throw const AudioBackendException('MIDI 트랙 매핑 범위 오류');
      }
      return timing;
    } on FormatException {
      throw const AudioBackendException('지원하지 않거나 손상된 MIDI 파일입니다');
    } on FileSystemException {
      throw const AudioBackendException('MIDI 파일을 열 수 없습니다');
    }
  }

  @override
  OfflineReadiness readiness(SetlistSong song) {
    if (song.source == SongSource.midiBand) {
      try {
        _readMidi(song);
        final sf2 = song.soundFontPath.trim();
        return OfflineReadiness(
          [],
          warnings: [
            if (sf2.isNotEmpty && !File(sf2).existsSync())
              'SF2 파일을 찾을 수 없어 내장 밴드 신스를 사용합니다',
            ...song.sheet.warnings,
          ],
        );
      } on AudioBackendException catch (error) {
        return OfflineReadiness([error.message]);
      }
    }
    final pair = song.audio;
    final noStem = pair.hasVocal && pair.vocalPath.trim().isEmpty;
    return OfflineReadiness(
      [
        if (_wav(pair.mrPath)?.rate != sampleRate) 'MR WAV 형식 또는 샘플레이트 오류',
        if (pair.hasVocal &&
            !noStem &&
            _wav(pair.vocalPath)?.rate != sampleRate)
          '보컬 WAV 형식 또는 샘플레이트 오류',
        if (noStem) 'MR과 합산할 분리 보컬 WAV가 필요합니다',
      ],
      warnings: [
        if (!pair.aligned && pair.secondaryPath.trim().isNotEmpty)
          'MR과 보컬/AR 정렬 미확인 · MR 단독 재생 가능',
        ...song.sheet.warnings,
      ],
    );
  }

  int _frame(double beat, SetlistSong song, _MidiTiming? timing) =>
      timing?.frameAt(beat, song.meter, sampleRate) ??
      (beat * sampleRate * 60 / song.bpm).round();

  _Band _loadBand(SetlistSong song) {
    final band = _api.bandCreate(sampleRate);
    if (band == nullptr) throw const AudioBackendException('밴드 메모리 할당 실패');
    Pointer<Uint8> path = nullptr;
    try {
      path = _path(song.midiPath);
      _check(_api.bandLoad(band, path), 'MIDI 불러오기');
      for (final entry in song.trackMapping.entries) {
        _check(_api.bandSetBus(band, entry.key, entry.value.index), '트랙 매핑');
      }
      _check(_api.bandTranspose(band, 0), '밴드 키 초기화');
      return band;
    } catch (_) {
      _api.bandDestroy(band);
      rethrow;
    } finally {
      _api.free(path.cast());
    }
  }

  @override
  void selectSong(
    SetlistSong song, {
    required bool keepPad,
    required double vocalLevel,
  }) => stageSong(
    song,
    keepPad: keepPad,
    vocalLevel: vocalLevel,
    continuePlaying: false,
  );

  @override
  void stageSong(
    SetlistSong song, {
    required bool keepPad,
    required double vocalLevel,
    required bool continuePlaying,
  }) {
    _requireOpen();
    final audio = song.source == SongSource.audioTrack;
    final mr = audio ? _wav(song.audio.mrPath) : null;
    if (audio && (mr == null || !readiness(song).ready)) {
      throw const AudioBackendException('다음 곡 WAV 미준비 · 현재 패드 유지');
    }
    final timing = audio ? null : _readMidi(song);
    final count = song.sheet.sections.length;
    if (count > 128 ||
        !vocalLevel.isFinite ||
        vocalLevel < 0 ||
        vocalLevel > 1) {
      throw const AudioBackendException('곡의 섹션 수 또는 보컬 레벨 범위 오류');
    }
    var frames = mr?.frames ?? 0;
    final previousBand = _band;
    _Band nextBand = nullptr;
    var attached = false;
    final start = song.countIn ? 0 : (song.intro?.startBar ?? 1) - 1;
    Pointer<Uint8> mrPath = nullptr, vocalPath = nullptr;
    Pointer<_Section> sections = nullptr;
    try {
      if (timing != null) {
        nextBand = _loadBand(song);
        final info = _allocate(sizeOf<_BandInfo>()).cast<_BandInfo>();
        try {
          _check(_api.bandInfo(nextBand, info), '밴드 길이 조회');
          frames = info.ref.totalFrames;
        } finally {
          _api.free(info.cast());
        }
        if (frames <= 0) throw const AudioBackendException('재생할 MIDI 노트가 없습니다');
      }
      mrPath = _path(audio ? song.audio.mrPath : null);
      vocalPath = _path(
        audio && song.audio.hasVocal ? song.audio.vocalPath : null,
      );
      if (count > 0) sections = _allocate(count * sizeOf<_Section>()).cast();
      for (var i = 0; i < count; i++) {
        final marker = song.sheet.sections[i];
        final first = _frame(
          (marker.startBar - 1) * song.meter.barBeats,
          song,
          timing,
        ).clamp(0, frames - 1);
        sections[i]
          ..start = first
          ..end = _frame(
            marker.endBar * song.meter.barBeats,
            song,
            timing,
          ).clamp(first + 1, frames);
      }
      // This backend owns the synchronous pull renderer. Drain commands at
      // the quiescent point without advancing the cursor or emitting samples.
      final switchesBand = nextBand != nullptr || previousBand != nullptr;
      if (switchesBand) _api.render(_engine, _render, 0);
      if (nextBand != nullptr) {
        _check(_api.bandAttach(_engine, nextBand), '밴드 연결');
        attached = true;
      }
      final token = ++_songToken;
      _check(
        _api.stage(
          _engine,
          mrPath,
          vocalPath,
          audio && song.audio.hasVocal
              ? (song.audio.offset.inMicroseconds * sampleRate / 1000000)
                    .round()
              : 0,
          sections,
          count,
          _frame(
            start * song.meter.barBeats,
            song,
            timing,
          ).clamp(0, frames - 1),
          vocalLevel,
          continuePlaying ? 1 : 0,
          keepPad ? keyToPadMidi(song.key) : -1,
          1.5,
          token,
        ),
        '곡 전환',
      );
      if (switchesBand) {
        _api.render(_engine, _render, 0);
        // WAV now owns transport. Release the old MIDI data off the render path.
        if (nextBand == nullptr) {
          _check(_api.bandAttach(_engine, nullptr), '밴드 연결 해제');
        }
        if (previousBand != nullptr) _api.bandDestroy(previousBand);
        _band = nextBand;
        nextBand = nullptr;
      }
      _pendingSwap = switchesBand ? null : token;
      _restage = false;
      _keepPad = keepPad;
      _vocalTarget = vocalLevel;
      _appliedSectionToken = null;
      _song = song;
      _frames = frames;
      _timing = timing;
      if (!keepPad && readState().padOn) setPad(false, song.key);
    } finally {
      if (nextBand != nullptr) {
        if (attached) _api.bandAttach(_engine, previousBand);
        _api.bandDestroy(nextBand);
      }
      _api.free(mrPath.cast());
      _api.free(vocalPath.cast());
      _api.free(sections.cast());
      reclaimRetired();
    }
  }

  @override
  void play() {
    _requireOpen();
    final song = _song;
    if (_restage && song != null) {
      selectSong(
        song,
        keepPad: _keepPad && readState().padOn,
        vocalLevel: _vocalTarget,
      );
    }
    _check(_api.play(_engine), '재생');
  }

  @override
  void pause() {
    _requireOpen();
    _check(_api.pause(_engine), '일시 정지');
  }
  @override
  void seek(double quarterBeat) {
    _requireOpen();
    if (_frames == 0) return;
    _check(
      _api.seek(
        _engine,
        _frame(quarterBeat, _song!, _timing).clamp(0, _frames - 1),
      ),
      '위치 이동',
    );
  }

  // Arbitrary A/B ranges remain on the controller clock. Named section loops
  // use the renderer's sample-exact section markers.
  @override
  void setLoop(BeatRange? range) {}

  @override
  void setPad(bool enabled, String key) {
    _requireOpen();
    _check(_api.pad(_engine, enabled ? 1 : 0, keyToPadMidi(key), .75), '패드');
  }
  @override
  void setTranspose(int semitones) {
    if (hasBand) _check(_api.bandTranspose(_band, semitones), '밴드 키 변경');
  }

  @override
  void triggerBuildup() {
    if (hasBand) _check(_api.bandBuildup(_band, .75), '심벌 빌드업');
  }

  @override
  void setMix(Map<ChannelBus, double> gains, {required bool muteBacking}) {
    _requireOpen();
    _check(_api.mute(_engine, muteBacking ? 1 : 0), '반주 뮤트');
  }

  @override
  void fadeVocal(double level, Duration duration) {
    _requireOpen();
    _vocalTarget = level;
    _check(
      duration <= Duration.zero
          ? _api.immediate(_engine, level, sliderSmoothingSeconds)
          : _api.vocal(_engine, level, duration.inMicroseconds / 1000000),
      '보컬',
    );
  }

  @override
  void setLiveMode(bool live) {
    _requireOpen();
    _check(_api.live(_engine, live ? 1 : 0), '라이브 모드');
    _live = live;
  }

  @override
  void setBusStates(Map<ChannelBus, ChannelState> channels, Dynamics dynamics) {
    _requireOpen();
    for (final entry in channels.entries) {
      final bus = entry.key;
      final channel = entry.value;
      final value = _bus.ref
        ..fader = channel.fader
        ..preset = dynamics.gains[bus.index]
        ..muted = channel.muted ? 1 : 0
        ..solo = !_live && channel.solo ? 1 : 0;
      _check(_api.bus(_engine, bus.index, value), '채널 믹서');
    }
  }

  @override
  void queueSection(
    int sectionIndex, {
    required bool loop,
    required double applyBeat,
    required int token,
  }) {
    _requireOpen();
    if (!rendersSections) return;
    final state = readState();
    final framesUntil = _frame(applyBeat, _song!, _timing) - state.songFrame;
    _check(
      _api.queue(
        _engine,
        sectionIndex,
        loop ? 1 : 0,
        state.outputFrame + (framesUntil < 0 ? 0 : framesUntil),
        token,
      ),
      '섹션 예약',
    );
  }

  @override
  void cancelTransition(int token) {
    _requireOpen();
    if (rendersSections) _check(_api.cancel(_engine, token), '섹션 예약 취소');
  }

  @override
  void muteBackingKeepPad() {
    _requireOpen();
    _check(_api.mute(_engine, 1), '반주 뮤트');
  }
  @override
  void panicStop() {
    if (_disposed) return;
    pollEvents();
    _restage = _pendingSwap != null;
    _api.panic(_engine);
  }

  void simulateRouteLost() {
    if (_disposed) return;
    pollEvents();
    _restage = _pendingSwap != null;
    _api.routeLost(_engine);
  }

  @override
  bool confirmRoute() {
    if (_disposed) return false;
    final state = readState();
    return !state.routeLocked ||
        _api.confirm(_engine, state.routeRevision) == 0;
  }

  void _requireOpen() {
    if (_disposed) throw StateError('Native audio engine disposed');
  }

  NativeEngineState readState() {
    _requireOpen();
    _check(_api.state(_engine, _state), '엔진 상태');
    final value = _state.ref;
    return NativeEngineState(
      outputFrame: value.outputFrame,
      songFrame: value.songFrame,
      routeRevision: value.routeRevision,
      padGeneration: value.padGeneration,
      playing: value.playing != 0,
      routeLocked: value.routeLocked != 0,
      padOn: value.padOn != 0,
      vocalGain: value.vocalGain,
    );
  }

  Float32List renderInterleaved(int frames) {
    _requireOpen();
    RangeError.checkNotNegative(frames);
    final result = Float32List(frames * 2);
    for (var offset = 0; offset < frames; offset += _renderFrames) {
      final count = (frames - offset).clamp(0, _renderFrames);
      _api.render(_engine, _render, count);
      result.setAll(offset * 2, _render.asTypedList(count * 2));
    }
    return result;
  }

  @override
  void pollEvents() {
    if (_disposed) return;
    while (_api.poll(_engine, _event) == 1) {
      final event = _event.ref;
      if (event.type == 1) _appliedSectionToken = event.token;
      if (event.type == 7 && event.token == _pendingSwap) _pendingSwap = null;
    }
  }

  int reclaimRetired() => _disposed ? 0 : _api.reclaim(_engine);
  @override
  void onMemoryPressure() {
    _midiCache = null;
    if (_disposed) return;
    reclaimRetired();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (hasBand) {
      _api.bandAttach(_engine, nullptr);
      _api.bandDestroy(_band);
      _band = nullptr;
    }
    _api.destroy(_engine);
    _midiCache = null;
    _timing = null;
    for (final pointer in [
      _state.cast<Void>(),
      _event.cast<Void>(),
      _bus.cast<Void>(),
      _render.cast<Void>(),
    ]) {
      _api.free(pointer);
    }
  }
}
