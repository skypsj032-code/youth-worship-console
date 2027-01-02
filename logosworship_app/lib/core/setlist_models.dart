import 'intro_timeline.dart';

enum SongSource { audioTrack, midiBand }

enum ChannelBus { drums, bass, guitar, piano, keys2, pad }

enum Dynamics {
  full('풀밴드', [1, 1, 1, 1, 1, 1]),
  medium('미디엄', [.7, 1, .5, 1, .7, 1]),
  keysAndPad('건반+패드', [0, 0, 0, 1, .5, 1]),
  padOnly('패드만', [0, 0, 0, 0, 0, 1]);

  const Dynamics(this.label, this.gains);
  final String label;
  final List<double> gains;
}

class ChannelState {
  const ChannelState({this.fader = 1, this.muted = false, this.solo = false});
  final double fader;
  final bool muted, solo;
  ChannelState copyWith({double? fader, bool? muted, bool? solo}) =>
      ChannelState(
        fader: fader?.clamp(0, 1) ?? this.fader,
        muted: muted ?? this.muted,
        solo: solo ?? this.solo,
      );
  double output(double multiplier, {required bool anySolo}) =>
      muted || (anySolo && !solo) ? 0 : fader * multiplier;
}

class AudioPair {
  const AudioPair({
    required this.mrPath,
    this.vocalPath = '',
    this.arPath = '',
    this.aligned = false,
    this.offset = Duration.zero,
  });
  final String mrPath, vocalPath, arPath;
  final bool aligned;
  final Duration offset;
  String get secondaryPath => vocalPath.trim().isNotEmpty ? vocalPath : arPath;
  bool get hasVocal => aligned && secondaryPath.trim().isNotEmpty;
}

enum SectionKind {
  intro('전주'),
  verse('벌스'),
  preChorus('프리코러스'),
  chorus('코러스'),
  bridge('브릿지'),
  interlude('간주'),
  tag('태그'),
  outro('아웃트로');

  const SectionKind(this.label);
  final String label;
}

class SongSection {
  const SongSection(this.kind, this.label, this.startBar, this.endBar);
  final SectionKind kind;
  final String label;
  final int startBar, endBar;
  bool contains(int bar) => startBar <= bar && bar <= endBar;
}

typedef ChordAnchor = ({int column, String chord});
typedef BarChord = ({int bar, double beat, String chord});

class LyricLine {
  const LyricLine(
    this.text,
    this.bar,
    this.beat, [
    this.chords = const [],
    this.sectionIndex,
  ]);
  final String text;
  final int bar;
  final double beat;
  final List<ChordAnchor> chords;
  final int? sectionIndex;
  LyricLine at(int bar, double beat) =>
      LyricLine(text, bar, beat, chords, sectionIndex);
}

class LyricSheet {
  const LyricSheet({
    this.sections = const [],
    this.lines = const [],
    this.chords = const [],
    this.warnings = const [],
    this.barChart,
  });
  final List<SongSection> sections;
  final List<LyricLine> lines;
  final List<BarChord> chords;
  final List<String> warnings;
  final List<BarChord>? barChart;
}

class SetlistSong {
  const SetlistSong({
    required this.id,
    required this.title,
    this.source = SongSource.audioTrack,
    this.bpm = 76,
    this.key = 'G',
    this.meter = const Meter(4, 4),
    this.totalBars = 16,
    this.audio = const AudioPair(mrPath: ''),
    this.midiPath = '',
    this.soundFontPath = '',
    this.startVocal = 0,
    this.sheet = const LyricSheet(),
    this.trackMapping = const {},
    this.intro,
    this.loop,
    this.countIn = false,
  }) : assert(totalBars > 0),
       assert(bpm > 0),
       assert(startVocal >= 0 && startVocal <= 1);
  final String id, title, key, midiPath, soundFontPath;
  final SongSource source;
  final AudioPair audio;
  final int bpm, totalBars;
  final Meter meter;
  final double startVocal;
  final LyricSheet sheet;
  final Map<int, ChannelBus> trackMapping;
  final BarRange? intro, loop;
  final bool countIn;
  SetlistSong copyWith({
    String? title,
    String? key,
    int? bpm,
    int? totalBars,
    Meter? meter,
    SongSource? source,
    AudioPair? audio,
    String? midiPath,
    String? soundFontPath,
    double? startVocal,
    LyricSheet? sheet,
    Map<int, ChannelBus>? trackMapping,
  }) => SetlistSong(
    id: id,
    title: title ?? this.title,
    source: source ?? this.source,
    bpm: bpm ?? this.bpm,
    key: key ?? this.key,
    meter: meter ?? this.meter,
    totalBars: totalBars ?? this.totalBars,
    audio: audio ?? this.audio,
    midiPath: midiPath ?? this.midiPath,
    soundFontPath: soundFontPath ?? this.soundFontPath,
    startVocal: startVocal?.clamp(0, 1) ?? this.startVocal,
    sheet: sheet ?? this.sheet,
    trackMapping: trackMapping ?? this.trackMapping,
    intro: intro,
    loop: loop,
    countIn: countIn,
  );
}

class OfflineReadiness {
  const OfflineReadiness(this.issues, {this.warnings = const []});
  final List<String> issues;
  final List<String> warnings;
  bool get ready => issues.isEmpty;
  factory OfflineReadiness.check(
    SetlistSong song,
    bool Function(String) verified,
  ) {
    final paths = song.source == SongSource.audioTrack
        ? {
            'MR': song.audio.mrPath,
            if (song.audio.hasVocal) '보컬/AR': song.audio.secondaryPath,
          }
        : {'MIDI': song.midiPath, 'SF2': song.soundFontPath};
    return OfflineReadiness(
      [
        for (final item in paths.entries)
          if (item.value.trim().isEmpty || !verified(item.value))
            '${item.key} 로컬 자산 미검증',
        if (song.sheet.sections.any(
          (s) =>
              s.startBar < 1 ||
              s.endBar < s.startBar ||
              s.endBar > song.totalBars,
        ))
          '섹션 마커 범위 오류',
      ],
      warnings: [
        if (song.source == SongSource.audioTrack &&
            song.audio.secondaryPath.trim().isNotEmpty &&
            !song.audio.aligned)
          'MR과 보컬/AR 정렬 미확인 · MR 단독 재생 가능',
        ...song.sheet.warnings,
      ],
    );
  }
}
