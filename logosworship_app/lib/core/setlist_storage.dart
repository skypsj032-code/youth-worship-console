import 'dart:convert';
import 'dart:io';

import 'intro_timeline.dart';
import 'setlist_models.dart';

class SetlistSnapshot {
  SetlistSnapshot(
    List<SetlistSong> songs,
    Map<ChannelBus, ChannelState> channels,
  ) : songs = List.unmodifiable(songs),
      channels = Map.unmodifiable(channels);

  final List<SetlistSong> songs;
  final Map<ChannelBus, ChannelState> channels;
}

abstract interface class SetlistRepository {
  Future<SetlistSnapshot?> load();
  Future<void> save(SetlistSnapshot snapshot);
}

class InMemorySetlistRepository implements SetlistRepository {
  SetlistSnapshot? _value;

  @override
  Future<SetlistSnapshot?> load() async => _value;

  @override
  Future<void> save(SetlistSnapshot snapshot) async {
    // Round-trip so tests and callers cannot accidentally share mutable nested data.
    _value = _decode(_encode(snapshot));
  }
}

class FileSetlistRepository implements SetlistRepository {
  FileSetlistRepository(this.file);

  final File file;
  Future<void> _writes = Future.value();

  @override
  Future<SetlistSnapshot?> load() async {
    await _writes;
    try {
      return _decode(jsonDecode(await file.readAsString()));
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    } on TypeError {
      return null;
    }
  }

  @override
  Future<void> save(SetlistSnapshot snapshot) {
    final json = jsonEncode(_encode(snapshot));
    final write = _writes.then((_) async {
      await file.parent.create(recursive: true);
      final temporary = await file.parent.createTemp('.setlist-');
      try {
        final pending = File(
          '${temporary.path}${Platform.pathSeparator}data.json',
        );
        await pending.writeAsString(json, flush: true);
        await pending.rename(file.path);
      } finally {
        await temporary.delete(recursive: true);
      }
    });
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }
}

Map<String, Object?> _encode(SetlistSnapshot snapshot) => {
  'version': 1,
  'songs': snapshot.songs.map(_encodeSong).toList(),
  'channels': {
    for (final entry in snapshot.channels.entries)
      entry.key.name: {'fader': entry.value.fader, 'muted': entry.value.muted},
  },
};

Map<String, Object?> _encodeSong(SetlistSong song) => {
  'id': song.id,
  'title': song.title,
  'source': song.source.name,
  'bpm': song.bpm,
  'key': song.key,
  'bars': song.totalBars,
  'meter': [song.meter.numerator, song.meter.denominator],
  'midi': song.midiPath,
  'sf2': song.soundFontPath,
  'startVocal': song.startVocal,
  'audio': {
    'mr': song.audio.mrPath,
    'vocal': song.audio.vocalPath,
    'ar': song.audio.arPath,
    'aligned': song.audio.aligned,
    'offsetUs': song.audio.offset.inMicroseconds,
  },
  'trackMapping': {
    for (final entry in song.trackMapping.entries)
      entry.key.toString(): entry.value.name,
  },
  'intro': _encodeRange(song.intro),
  'loop': _encodeRange(song.loop),
  'countIn': song.countIn,
  'sheet': {
    'sections': [
      for (final s in song.sheet.sections)
        [s.kind.name, s.label, s.startBar, s.endBar],
    ],
    'lines': [
      for (final line in song.sheet.lines)
        [
          line.text,
          line.bar,
          line.beat,
          [
            for (final anchor in line.chords) [anchor.column, anchor.chord],
          ],
          line.sectionIndex,
        ],
    ],
    'chords': _encodeChords(song.sheet.chords),
    'barChart': song.sheet.barChart == null
        ? null
        : _encodeChords(song.sheet.barChart!),
    'warnings': song.sheet.warnings,
  },
};

List<int>? _encodeRange(BarRange? range) =>
    range == null ? null : [range.startBar, range.endBar];

List<List<Object>> _encodeChords(List<BarChord> chords) => [
  for (final chord in chords) [chord.bar, chord.beat, chord.chord],
];

SetlistSnapshot _decode(Object? raw) {
  final data = raw as Map<String, dynamic>;
  if (data['version'] != 1) {
    throw const FormatException('Unsupported setlist version');
  }
  final songs = (data['songs'] as List)
      .map((value) => _decodeSong(value as Map<String, dynamic>))
      .toList();
  if (songs.isEmpty ||
      songs.map((song) => song.id).toSet().length != songs.length) {
    throw const FormatException('Invalid setlist items');
  }
  final channels = data['channels'] as Map<String, dynamic>;
  return SetlistSnapshot(songs, {
    for (final bus in ChannelBus.values)
      if (channels[bus.name] case final Map<String, dynamic> state)
        bus: ChannelState(
          fader: _level(state['fader']),
          muted: state['muted'] as bool,
        ),
  });
}

double _level(Object? value) {
  final level = (value as num).toDouble();
  if (!level.isFinite || level < 0 || level > 1) {
    throw const FormatException('Invalid level');
  }
  return level;
}

SetlistSong _decodeSong(Map<String, dynamic> data) {
  final signature = List<int>.from(data['meter'] as List);
  final totalBars = data['bars'] as int;
  final bpm = data['bpm'] as int;
  final id = data['id'] as String;
  if (signature.length != 2 ||
      signature.any((value) => value <= 0) ||
      bpm <= 0 ||
      totalBars <= 0 ||
      id.isEmpty) {
    throw const FormatException('Invalid song timeline');
  }
  final meter = Meter(signature.first, signature.last);
  final audio = data['audio'] as Map<String, dynamic>;
  final sheet = data['sheet'] as Map<String, dynamic>;
  final tracks = data['trackMapping'] as Map<String, dynamic>;
  BarRange? range(Object? raw) {
    if (raw == null) return null;
    final values = List<int>.from(raw as List);
    if (values.length != 2 ||
        values[0] < 1 ||
        values[1] < values[0] ||
        values[1] > totalBars) {
      throw const FormatException('Invalid bar range');
    }
    return (startBar: values[0], endBar: values[1]);
  }

  double beat(Object? value) {
    final beat = (value as num).toDouble();
    if (!beat.isFinite || beat < 0 || beat >= meter.barBeats) {
      throw const FormatException('Invalid beat');
    }
    return beat;
  }

  int bar(Object? value) {
    final number = value as int;
    if (number < 1 || number > totalBars) {
      throw const FormatException('Invalid bar');
    }
    return number;
  }

  List<BarChord> decodeChords(Object? raw) => List.unmodifiable([
    for (final item in (raw as List).cast<List>())
      (
        bar: bar(item.elementAtOrNull(0)),
        beat: beat(item.elementAtOrNull(1)),
        chord: item.elementAtOrNull(2) as String,
      ),
  ]);

  return SetlistSong(
    id: id,
    title: data['title'] as String,
    source: SongSource.values.byName(data['source'] as String),
    bpm: bpm,
    key: data['key'] as String,
    totalBars: totalBars,
    meter: meter,
    midiPath: data['midi'] as String,
    soundFontPath: data['sf2'] as String,
    startVocal: _level(data['startVocal']),
    audio: AudioPair(
      mrPath: audio['mr'] as String,
      vocalPath: audio['vocal'] as String,
      arPath: audio['ar'] as String,
      aligned: audio['aligned'] as bool,
      offset: Duration(microseconds: audio['offsetUs'] as int),
    ),
    trackMapping: Map.unmodifiable({
      for (final entry in tracks.entries)
        int.parse(entry.key): ChannelBus.values.byName(entry.value as String),
    }),
    intro: range(data['intro']),
    loop: range(data['loop']),
    countIn: data['countIn'] as bool,
    sheet: LyricSheet(
      sections: List.unmodifiable([
        for (final item in (sheet['sections'] as List).cast<List>())
          SongSection(
            SectionKind.values.byName(item.elementAtOrNull(0) as String),
            item.elementAtOrNull(1) as String,
            bar(item.elementAtOrNull(2)),
            bar(item.elementAtOrNull(3)),
          ),
      ]),
      lines: List.unmodifiable([
        for (final item in (sheet['lines'] as List).cast<List>())
          LyricLine(
            item.elementAtOrNull(0) as String,
            bar(item.elementAtOrNull(1)),
            beat(item.elementAtOrNull(2)),
            List.unmodifiable([
              for (final a in (item.elementAtOrNull(3) as List).cast<List>())
                (
                  column: a.elementAtOrNull(0) as int,
                  chord: a.elementAtOrNull(1) as String,
                ),
            ]),
            item.elementAtOrNull(4) as int?,
          ),
      ]),
      chords: decodeChords(sheet['chords']),
      barChart: sheet['barChart'] == null
          ? null
          : decodeChords(sheet['barChart']),
      warnings: List.unmodifiable(List<String>.from(sheet['warnings'] as List)),
    ),
  );
}
