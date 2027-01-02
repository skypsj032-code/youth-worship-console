import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'intro_timeline.dart';
import 'lyrics_section_engine.dart';
import 'setlist_models.dart';
import 'setlist_storage.dart';

enum ConsoleMode { rehearsal, live }

enum CueState { queued, transitioning, active, blocked }

abstract interface class WorshipAudioBackend {
  bool get simulated;
  OfflineReadiness readiness(SetlistSong song);
  bool get outputReady;
  String get outputLabel;
  bool get wakeLock;
  bool get doNotDisturb;
  void keepScreenOn(bool value);
  void selectSong(
    SetlistSong song, {
    required bool keepPad,
    required double vocalLevel,
  });
  void play();
  void pause();
  void seek(double quarterBeat);
  void setLoop(BeatRange? range);
  void setPad(bool enabled, String key);
  void setTranspose(int semitones);
  void triggerBuildup();
  void setMix(Map<ChannelBus, double> gains, {required bool muteBacking});
  void fadeVocal(double level, Duration duration);
  void muteBackingKeepPad();
  void panicStop();
  void setLiveMode(bool live);
  void setBusStates(Map<ChannelBus, ChannelState> channels, Dynamics dynamics);
  void queueSection(
    int sectionIndex, {
    required bool loop,
    required double applyBeat,
    required int token,
  });
  void cancelTransition(int token);
  void pollEvents();
  bool confirmRoute();
  void onMemoryPressure();
  void dispose();
}

abstract interface class RenderedSectionBackend {
  bool get rendersSections;
  int? get appliedSectionToken;
  void stageSong(
    SetlistSong song, {
    required bool keepPad,
    required double vocalLevel,
    required bool continuePlaying,
  });
}

class AudioBackendException implements Exception {
  const AudioBackendException(this.message);
  final String message;
  @override
  String toString() => message;
}

@immutable
class PlaybackTick {
  const PlaybackTick({
    this.position = 0,
    this.bar = 1,
    this.beat = 0,
    this.pulse = 1,
    this.effectiveVocal = 0,
    this.fadeProgress = 1,
  });
  final double position, beat, effectiveVocal, fadeProgress;
  final int bar, pulse;

  Object get _values =>
      (position, bar, beat, pulse, effectiveVocal, fadeProgress);
  @override
  bool operator ==(Object other) =>
      other is PlaybackTick && other._values == _values;
  @override
  int get hashCode => _values.hashCode;
}

class SimulatedAudioBackend implements WorshipAudioBackend {
  SimulatedAudioBackend({this.verifiedAsset});
  final bool Function(String)? verifiedAsset;
  @override
  void setLiveMode(bool live) {}
  @override
  void setBusStates(
    Map<ChannelBus, ChannelState> channels,
    Dynamics dynamics,
  ) {}
  @override
  void queueSection(
    int sectionIndex, {
    required bool loop,
    required double applyBeat,
    required int token,
  }) {}
  @override
  void cancelTransition(int token) {}
  @override
  void pollEvents() {}
  @override
  bool confirmRoute() => outputReady;
  @override
  void onMemoryPressure() {}
  @override
  void dispose() {}
  @override
  bool get simulated => true;
  @override
  bool outputReady = true;
  @override
  String get outputLabel => '시뮬레이션 · 무음';
  @override
  bool get wakeLock => false;
  @override
  bool get doNotDisturb => false;
  bool playing = false, pad = false, backingMuted = false;
  double position = 0, vocal = 0;
  int transpose = 0;
  String padKey = '';
  Map<ChannelBus, double> gains = const {};
  BeatRange? loop;
  @override
  OfflineReadiness readiness(SetlistSong song) =>
      OfflineReadiness.check(song, verifiedAsset ?? (path) => false);
  @override
  void keepScreenOn(bool value) {}
  @override
  void selectSong(
    SetlistSong song, {
    required bool keepPad,
    required double vocalLevel,
  }) {
    position = 0;
    loop = null;
    vocal = vocalLevel;
    playing = false;
    transpose = 0;
    pad = keepPad && pad;
    if (pad) padKey = song.key;
  }

  @override
  void play() => playing = true;
  @override
  void pause() => playing = false;
  @override
  void seek(double quarterBeat) => position = quarterBeat;
  @override
  void setLoop(BeatRange? range) => loop = range;
  @override
  void setPad(bool enabled, String key) {
    pad = enabled;
    padKey = key;
  }

  @override
  void setTranspose(int semitones) => transpose = semitones;
  @override
  void triggerBuildup() {}
  @override
  void setMix(Map<ChannelBus, double> gains, {required bool muteBacking}) {
    this.gains = Map.unmodifiable(gains);
    backingMuted = muteBacking;
  }

  @override
  void fadeVocal(double level, Duration duration) => vocal = level;
  @override
  void muteBackingKeepPad() => backingMuted = true;
  @override
  void panicStop() {
    playing = false;
    pad = false;
    backingMuted = true;
    vocal = 0;
    loop = null;
    gains = const {};
  }
}

class ConsoleController {
  ConsoleController(
    this.backend,
    List<SetlistSong> songs, {
    this.repository,
    Map<ChannelBus, ChannelState> savedChannels = const {},
  }) : _songs = List.of(songs) {
    if (songs.isEmpty) throw ArgumentError('셋리스트에 곡이 필요합니다');
    for (final entry in savedChannels.entries) {
      _channels[entry.key] = entry.value.copyWith(solo: false);
    }
    _select(0, keepPad: false);
  }
  final WorshipAudioBackend backend;
  final playbackTick = ValueNotifier<PlaybackTick>(const PlaybackTick());
  int _cueToken = 0;
  int? _pendingCue;
  bool _renderedLoop = false;
  RenderedSectionBackend? get _renderedSections {
    final audio = backend;
    return audio is RenderedSectionBackend
        ? audio as RenderedSectionBackend
        : null;
  }

  final SetlistRepository? repository;
  Future<void> _save = Future.value();
  SetlistSnapshot? _pendingSave;
  bool _saving = false;
  Future<void> flushStorage() => _save;
  String? storageWarning;
  final List<SetlistSong> _songs;
  final _changes = StreamController<void>.broadcast(sync: true);
  final _channels = {
    for (final bus in ChannelBus.values) bus: const ChannelState(),
  };
  ConsoleMode _mode = ConsoleMode.rehearsal;
  ConsoleMode get mode => _mode;
  List<SetlistSong> get songs => List.unmodifiable(_songs);
  Map<ChannelBus, ChannelState> get channels => Map.unmodifiable(_channels);
  Stream<void> get changes => _changes.stream;
  int _index = 0;
  bool _songSelected = false;
  int get index => _index;
  SetlistSong get song => _songs[index];
  OfflineReadiness get readiness => backend.readiness(song);
  bool get allOfflineReady =>
      _songs.every((song) => backend.readiness(song).ready);
  int transpose = 0;
  String get currentKey =>
      LyricsSectionEngine.transposeChord(song.key, transpose);
  bool playing = false, padOn = false, backingMuted = false, stopped = false;
  double position = 0, vocal = 0, vocalTarget = 0;
  double _vocalFrom = 0, _fadeRemaining = 0, _fadeTotal = 0, _padTransition = 0;
  static const vocalFade = Duration(milliseconds: 1700);
  Dynamics dynamics = Dynamics.full;
  Dynamics? queuedDynamics;
  int? queuedTranspose;
  int? queuedSection, loopSection;
  bool _queueRepeat = false;
  String? _blocked;
  String? get blockedReason => _blocked;
  CueState get state => _blocked != null
      ? CueState.blocked
      : queuedSection != null ||
            queuedDynamics != null ||
            queuedTranspose != null
      ? CueState.queued
      : _fadeRemaining > 0 || _padTransition > 0
      ? CueState.transitioning
      : CueState.active;
  double get fadeProgress =>
      _fadeTotal == 0 ? 1 : 1 - _fadeRemaining / _fadeTotal;
  int get bar =>
      (position / song.meter.barBeats).floor().clamp(0, song.totalBars - 1) + 1;
  double get beat => position < 0 ? 0 : position % song.meter.barBeats;
  int get pulse => beat ~/ song.meter.pulse + 1;
  bool get vocalAvailable =>
      song.source == SongSource.audioTrack && song.audio.hasVocal;
  double get effectiveVocal =>
      backingMuted || dynamics == Dynamics.padOnly || stopped ? 0 : vocal;
  SongSection? get activeSection =>
      song.sheet.sections.where((section) => section.contains(bar)).firstOrNull;
  IntroTimeline get _timeline => IntroTimeline(song.totalBars, song.meter);
  bool _preroll = false;
  double _introEnd = 0;
  bool get inIntro => _preroll && position >= 0;
  bool get countingIn => _preroll && position < 0;
  bool get needsClock =>
      playing || padOn || _fadeRemaining > 0 || _padTransition > 0;

  double channelGain(ChannelBus bus) {
    if (stopped || (bus == ChannelBus.pad ? !padOn : backingMuted)) return 0;
    final solo =
        mode == ConsoleMode.rehearsal &&
        _channels.values.any((channel) => channel.solo && !channel.muted);
    return _channels[bus]!.output(dynamics.gains[bus.index], anySolo: solo);
  }

  Object get _structuralState => (
    playing,
    padOn,
    backingMuted,
    stopped,
    state,
    activeSection,
    dynamics,
    transpose,
    queuedSection,
    loopSection,
    queuedDynamics,
    queuedTranspose,
    countingIn,
    inIntro,
    blockedReason,
  );

  void _syncTick() {
    playbackTick.value = PlaybackTick(
      position: position,
      bar: bar,
      beat: beat,
      pulse: pulse,
      effectiveVocal: effectiveVocal,
      fadeProgress: fadeProgress,
    );
  }

  void _notify() {
    _syncTick();
    _changes.add(null);
  }

  void handleMemoryPressure() => backend.onMemoryPressure();
  void _persist() {
    final target = repository;
    if (target == null) return;
    _pendingSave = SetlistSnapshot(_songs, _channels);
    if (_saving) return;
    _saving = true;
    _save = _savePending(target);
  }

  Future<void> _savePending(SetlistRepository target) async {
    while (_pendingSave != null) {
      final snapshot = _pendingSave!;
      _pendingSave = null;
      try {
        await target.save(snapshot);
        if (storageWarning != null) {
          storageWarning = null;
          if (!_changes.isClosed) _notify();
        }
      } on Exception {
        storageWarning = '셋리스트를 저장하지 못했습니다';
        if (!_changes.isClosed) _notify();
      }
    }
    _saving = false;
  }

  void _block(String reason) {
    _blocked = reason;
    _notify();
  }

  bool _lastMixMuted = false;
  void _mix() {
    final muted = backingMuted || stopped || dynamics == Dynamics.padOnly;
    if (muted && !_lastMixMuted) {
      _fadeRemaining = 0;
      vocal = vocalTarget;
    }
    if (!muted && _lastMixMuted && vocalAvailable) {
      backend.fadeVocal(vocalTarget, Duration.zero);
    }
    _lastMixMuted = muted;
    backend.setBusStates(_channels, dynamics);
    backend.setMix({
      for (final bus in ChannelBus.values) bus: channelGain(bus),
    }, muteBacking: muted);
  }

  void setMode(ConsoleMode value) {
    if (mode == value) return;
    _mode = value;
    _blocked = null;
    if (value == ConsoleMode.live) {
      _channels.updateAll((_, channel) => channel.copyWith(solo: false));
    }
    backend.setLiveMode(value == ConsoleMode.live);
    backend.keepScreenOn(value == ConsoleMode.live);
    _mix();
    _notify();
  }

  void setChannel(
    ChannelBus bus, {
    double? fader,
    bool? mute,
    bool? solo,
    bool confirmLiveUnmute = false,
  }) {
    if (solo != null && mode == ConsoleMode.live) {
      _block('Solo는 리허설에서 사용할 수 있습니다');
      return;
    }
    final current = _channels[bus]!;
    if (mode == ConsoleMode.live &&
        mute == false &&
        current.muted &&
        !confirmLiveUnmute) {
      _block('길게 눌러 수동 뮤트를 해제하세요');
      return;
    }
    _channels[bus] = current.copyWith(fader: fader, muted: mute, solo: solo);
    if (fader != null || mute != null) _persist();
    _blocked = null;
    _mix();
    _notify();
  }

  void setPad(bool enabled) {
    if (enabled && !backend.outputReady) {
      _block('오프라인 자산과 출력 연결을 확인하세요');
      return;
    }
    if (enabled && stopped) {
      _block('재생을 다시 시작해 주세요');
      return;
    }
    padOn = enabled;
    _blocked = null;
    backend.setPad(enabled, currentKey);
    _mix();
    _notify();
  }

  void setVocal(double level, {Duration? fadeDuration}) {
    if (!vocalAvailable || stopped) {
      _block('보컬 페어 또는 재생 상태를 확인하세요');
      return;
    }
    _blocked = null;
    vocalTarget = level.clamp(0, 1);
    if (backingMuted || dynamics == Dynamics.padOnly) {
      _fadeRemaining = 0;
      vocal = vocalTarget;
      _notify();
      return;
    }
    final duration = fadeDuration ?? vocalFade;
    if (duration <= Duration.zero || vocalTarget == vocal) {
      _fadeRemaining = 0;
      vocal = vocalTarget;
      backend.fadeVocal(vocal, Duration.zero);
      _notify();
      return;
    }
    _vocalFrom = vocal;
    _fadeRemaining = _fadeTotal =
        duration.inMicroseconds / Duration.microsecondsPerSecond;
    backend.fadeVocal(vocalTarget, duration);
    _notify();
  }

  void setDynamics(Dynamics value) {
    _blocked = null;
    if (playing) {
      queuedDynamics = queuedDynamics == value ? null : value;
    } else {
      dynamics = value;
      _mix();
    }
    _notify();
  }

  void changeKey(int semitones) {
    _blocked = null;
    final target = (transpose + semitones).clamp(-6, 11);
    if (playing) {
      queuedTranspose = queuedTranspose == target ? null : target;
    } else {
      _applyKey(target);
    }
    _notify();
  }

  void _applyKey(int value) {
    transpose = value;
    backend.setTranspose(value);
    if (padOn) backend.setPad(true, currentKey);
  }

  bool _canPlay() =>
      backend.outputReady && (backend.simulated || readiness.ready);

  void togglePlay() {
    if (playing) {
      playing = false;
      backend.pause();
      _notify();
      return;
    }
    if (!_canPlay()) {
      _block('오프라인 자산과 출력 연결을 확인하세요');
      return;
    }
    if (!_songSelected && !_select(index, keepPad: padOn)) return;
    if (stopped) {
      vocal = vocalTarget = vocalAvailable ? song.startVocal : 0;
      backend.fadeVocal(vocal, Duration.zero);
    }
    _blocked = null;
    stopped = false;
    backingMuted = false;
    playing = true;
    _mix();
    if (!countingIn || _renderedSections == null) backend.play();
    _notify();
  }

  void muteBackingKeepPad() {
    _blocked = null;
    backingMuted = true;
    _fadeRemaining = 0;
    vocal = vocalTarget;
    backend.muteBackingKeepPad();
    _mix();
    _notify();
  }

  void panicStop() {
    backend.panicStop();
    _lastMixMuted = true;
    stopped = true;
    playing = false;
    padOn = false;
    backingMuted = true;
    _fadeRemaining = 0;
    _padTransition = 0;
    vocal = vocalTarget = 0;
    queuedSection = null;
    _pendingCue = null;
    _renderedLoop = false;
    loopSection = null;
    queuedDynamics = null;
    queuedTranspose = null;
    _blocked = null;
    _notify();
  }

  void moveSong(int delta, {bool keepPad = true}) {
    if (delta == 0) return;
    final target = index + delta;
    if (target < 0 || target >= _songs.length) return;
    if (!backend.outputReady ||
        (!backend.simulated && !backend.readiness(_songs[target]).ready)) {
      _block('다음 곡 자산 또는 출력 미준비 · 현재 패드 유지');
      return;
    }
    final wasPlaying = playing && !backingMuted;
    if (!_select(
      target,
      keepPad: keepPad && padOn,
      continuePlaying: wasPlaying,
    )) {
      return;
    }
    if (wasPlaying && !playing) {
      togglePlay();
    } else {
      _notify();
    }
  }

  bool _select(
    int target, {
    required bool keepPad,
    bool continuePlaying = false,
  }) {
    final previousKey = currentKey;
    final next = _songs[target];
    final initialVocal =
        next.source == SongSource.audioTrack && next.audio.hasVocal
        ? next.startVocal
        : 0.0;
    final renderer = _renderedSections;
    final seamless = renderer != null && continuePlaying && !next.countIn;
    try {
      if (renderer == null) {
        backend.selectSong(next, keepPad: keepPad, vocalLevel: initialVocal);
      } else {
        renderer.stageSong(
          next,
          keepPad: keepPad,
          vocalLevel: initialVocal,
          continuePlaying: seamless,
        );
      }
    } on AudioBackendException catch (error) {
      _block(error.message);
      return false;
    }
    _songSelected = true;
    _pendingCue = null;
    _renderedLoop = false;
    _index = target;
    playing = seamless;
    transpose = 0;
    padOn = keepPad;
    _padTransition = keepPad && previousKey != currentKey ? 1.5 : 0;
    _blocked = null;
    queuedSection = null;
    queuedDynamics = null;
    queuedTranspose = null;
    loopSection = null;
    vocal = vocalTarget = vocalAvailable ? song.startVocal : 0;
    _fadeRemaining = 0;
    final intro = song.intro;
    _preroll = song.countIn || intro != null;
    _introEnd = intro == null ? 0 : intro.endBar * song.meter.barBeats;
    position = song.countIn
        ? -song.meter.barBeats
        : intro == null
        ? 0
        : (intro.startBar - 1) * song.meter.barBeats;
    if (renderer == null) backend.seek(position);
    _syncLoop();
    _mix();
    _syncTick();
    return true;
  }

  void cueSection(int section, {bool repeat = false}) {
    if (section < 0 || section >= song.sheet.sections.length) return;
    _blocked = null;
    if (playing && queuedSection == section && _queueRepeat == repeat) {
      _cancelCue();
      queuedSection = null;
    } else if (repeat && loopSection == section) {
      loopSection = null;
      if (_renderedLoop) backend.seek(position);
      _renderedLoop = false;
      backend.setLoop(null);
    } else if (playing) {
      try {
        _cancelCue();
        if (!_preroll) {
          final token = ++_cueToken;
          final nextBeat =
              ((position / song.meter.pulse + 1e-8).floor() + 1) *
              song.meter.pulse;
          backend.queueSection(
            section,
            loop: repeat,
            applyBeat: nextBeat,
            token: token,
          );
          _pendingCue = token;
        }
      } on AudioBackendException catch (error) {
        queuedSection = null;
        _block(error.message);
        return;
      }
      queuedSection = section;
      _queueRepeat = repeat;
    } else {
      _applySection(section, repeat);
    }
    _notify();
  }

  void _cancelCue() {
    final token = _pendingCue;
    if (token != null) backend.cancelTransition(token);
    _pendingCue = null;
  }

  void _applySection(int section, bool repeat, {bool rendered = false}) {
    final selected = song.sheet.sections[section];
    _preroll = false;
    position = (selected.startBar - 1) * song.meter.barBeats;
    loopSection = repeat ? section : null;
    _renderedLoop = rendered && repeat;
    if (!rendered) backend.seek(position);
    _syncLoop();
  }

  void _syncLoop() {
    final section = loopSection == null
        ? null
        : song.sheet.sections[loopSection!];
    final range = section == null
        ? song.loop
        : (startBar: section.startBar, endBar: section.endBar);
    backend.setLoop(
      _preroll || range == null ? null : _timeline.loopRange(0, range),
    );
  }

  // The default adapter advances from elapsed time. A native adapter can drive these
  // boundaries from its transport events using the same quarter-note positions.
  void advance(Duration elapsed) {
    backend.pollEvents();
    final before = _structuralState;
    if (!backend.outputReady && (playing || padOn)) {
      panicStop();
      _block('출력 연결 해제 · 전체 정지');
      return;
    }
    final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    if (seconds <= 0 ||
        (!playing && _fadeRemaining <= 0 && _padTransition <= 0)) {
      return;
    }
    _padTransition = math.max(0, _padTransition - seconds);
    if (_fadeRemaining > 0) {
      _fadeRemaining = math.max(0, _fadeRemaining - seconds);
      vocal = _vocalFrom + (vocalTarget - _vocalFrom) * fadeProgress;
    }
    if (playing) _advanceTransport(seconds * song.bpm / 60);
    final requested = queuedSection;
    final token = _pendingCue;
    if (requested != null &&
        token != null &&
        _renderedSections?.appliedSectionToken == token) {
      queuedSection = null;
      _pendingCue = null;
      _applySection(requested, _queueRepeat, rendered: true);
    }
    if (before != _structuralState) {
      _notify();
    } else {
      _syncTick();
    }
  }

  void _advanceTransport(double quarters) {
    final unit = song.meter.pulse;
    while (quarters > 1e-8 && playing) {
      final boundary = ((position / unit + 1e-8).floor() + 1) * unit;
      final step = boundary - position;
      if (quarters + 1e-8 < step) {
        position += quarters;
        break;
      }
      quarters -= step;
      final endedCountIn = countingIn && boundary >= 0;
      position = boundary;
      if (_preroll && position >= 0) {
        final intro = song.intro;
        if (intro != null && position == 0) {
          position = (intro.startBar - 1) * song.meter.barBeats;
          backend.seek(position);
        }
        if (position >= _introEnd) {
          _preroll = false;
          position = 0;
          backend.seek(0);
          _syncLoop();
        }
      }
      if (endedCountIn && _renderedSections != null) backend.play();
      final dynamics = queuedDynamics;
      if (dynamics != null) {
        final previous = this.dynamics;
        this.dynamics = dynamics;
        queuedDynamics = null;
        _mix();
        if (!backingMuted &&
            dynamics.index < previous.index &&
            (dynamics == Dynamics.full || dynamics == Dynamics.medium)) {
          backend.triggerBuildup();
        }
      }
      final key = queuedTranspose;
      if (key != null) {
        queuedTranspose = null;
        _applyKey(key);
      }
      final section = queuedSection;
      if (section != null &&
          (_pendingCue == null || _renderedSections?.rendersSections != true)) {
        _pendingCue = null;
        queuedSection = null;
        _applySection(section, _queueRepeat);
        continue;
      }
      if (_preroll) continue;
      final repeat = loopSection == null
          ? null
          : song.sheet.sections[loopSection!];
      final loop = repeat == null
          ? song.loop
          : (startBar: repeat.startBar, endBar: repeat.endBar);
      if (loop != null && position >= loop.endBar * song.meter.barBeats) {
        position = (loop.startBar - 1) * song.meter.barBeats;
        if (!_renderedLoop) backend.seek(position);
      } else if (position >= song.totalBars * song.meter.barBeats) {
        playing = false;
        backend.pause();
      }
    }
  }

  void editSong(SetlistSong value) {
    if (mode != ConsoleMode.rehearsal || value.id != song.id) return;
    final reload =
        value.source != song.source ||
        value.key != song.key ||
        value.bpm != song.bpm ||
        value.totalBars != song.totalBars ||
        value.meter != song.meter ||
        value.audio != song.audio ||
        value.midiPath != song.midiPath ||
        value.soundFontPath != song.soundFontPath ||
        value.startVocal != song.startVocal ||
        value.trackMapping != song.trackMapping;
    _songs[index] = value;
    _persist();
    if (reload) {
      _songSelected = false;
      if (!_select(index, keepPad: padOn)) {
        playing = false;
        backend.pause();
      }
    } else {
      int? retained(int? index) =>
          index != null && index < value.sheet.sections.length ? index : null;

      if (retained(queuedSection) == null) _cancelCue();
      queuedSection = retained(queuedSection);
      loopSection = retained(loopSection);
      _syncLoop();
    }
    _notify();
  }

  void reorder(int from, int to) {
    if (mode != ConsoleMode.rehearsal ||
        from < 0 ||
        to < 0 ||
        from >= _songs.length ||
        to >= _songs.length) {
      return;
    }
    final current = song;
    _songs.insert(to, _songs.removeAt(from));
    _persist();
    _index = _songs.indexOf(current);
    _notify();
  }

  void addSong(SetlistSong value) {
    if (mode != ConsoleMode.rehearsal ||
        _songs.any((song) => song.id == value.id)) {
      return;
    }
    _songs.add(value);
    _persist();
    _select(_songs.length - 1, keepPad: padOn);
    _notify();
  }

  void dispose() {
    backend.panicStop();
    backend.keepScreenOn(false);
    backend.dispose();
    playbackTick.dispose();
    _changes.close();
  }
}
