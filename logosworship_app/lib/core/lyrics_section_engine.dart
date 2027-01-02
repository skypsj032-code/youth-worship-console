import 'dart:math' as math;
import 'intro_timeline.dart';
import 'setlist_models.dart';

typedef _DraftLine = ({String text, List<ChordAnchor> chords});

class _Block {
  _Block([this.kind, this.number]);
  final SectionKind? kind;
  final int? number;
  final lines = <_DraftLine>[];
  final bars = <List<String>>[];
  String get fingerprint => lines
      .map((line) => line.text)
      .join(' ')
      .toLowerCase()
      .replaceAll(RegExp(r'[\s\p{P}]+', unicode: true), '');
  int get weight => math.max(1, math.max(lines.length, bars.length));
}

class LyricsSectionEngine {
  static final _chord = RegExp(
    r'^([A-Ga-g])([#b♯♭]?)(?:(m(?:aj|in)?|M|dim|aug|sus|add|alt|ø|°|\+|Δ)?([0-9#b+()°,a-zA-Z-]*))?(?:/([A-Ga-g][#b♯♭]?))?$',
  );
  static final _quality = RegExp(
    r'^(?:(?:maj|min|m|M|dim|aug|sus|add|alt|ø|°|\+|Δ)|(?:[#b]?\d+)|[(),-])*$',
  );
  static final _tokens = RegExp(r'\S+');
  static const _roots = {
    'C': 0,
    'D': 2,
    'E': 4,
    'F': 5,
    'G': 7,
    'A': 9,
    'B': 11,
  };
  static const _sharp = [
    'C',
    'C#',
    'D',
    'D#',
    'E',
    'F',
    'F#',
    'G',
    'G#',
    'A',
    'A#',
    'B',
  ];
  static const _flat = [
    'C',
    'Db',
    'D',
    'Eb',
    'E',
    'F',
    'Gb',
    'G',
    'Ab',
    'A',
    'Bb',
    'B',
  ];
  static const _degrees = [
    '1',
    'b2',
    '2',
    'b3',
    '3',
    '4',
    '#4',
    '5',
    'b6',
    '6',
    'b7',
    '7',
  ];
  static const _aliases = {
    SectionKind.intro: ['인', '인트로', '전주', 'intro', 'in'],
    SectionKind.verse: ['벌스', '절', 'verse', 'v'],
    SectionKind.preChorus: ['프리', '프리코러스', '연결구', 'pre', 'prechorus', 'pc'],
    SectionKind.chorus: ['코러스', '후렴', 'chorus', 'ch'],
    SectionKind.bridge: ['브릿지', '브리지', 'bridge', 'br'],
    SectionKind.interlude: ['간주', 'interlude'],
    SectionKind.tag: ['태그', 'tag'],
    SectionKind.outro: ['아웃트로', '엔딩', '마무리', 'outro', 'end'],
  };

  static (SectionKind, int?)? _header(
    String line, {
    required bool paragraphStart,
    required bool hasBody,
  }) {
    final wrapped = RegExp(r'^\[.*\]$|^\(.*\)\s*[:：]?$').hasMatch(line);
    final annotated = RegExp(
      r'\s+\(|\s+[x×]\s*\d|\s+[-–—]\s+|[:：]',
      caseSensitive: false,
    ).hasMatch(line);
    final value = line
        .replaceFirst(RegExp(r'^\[|^\('), '')
        .split(
          RegExp(r'\s+\(|\s+[x×]\s*\d|\s+[-–—]\s+|[:：]', caseSensitive: false),
        )
        .first
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\[\]()-]'), '');
    final kr = RegExp(r'^(\d+)절$').firstMatch(value);
    if (kr != null) return (SectionKind.verse, int.parse(kr[1]!));
    final match = RegExp(r'^([a-z가-힣]+)(\d*)$').firstMatch(value);
    if (match == null) return null;
    const ambiguous = {'인', 'in', '태그', 'tag', '엔딩', 'end'};
    if (ambiguous.contains(value) &&
        !wrapped &&
        !annotated &&
        !(paragraphStart && hasBody)) {
      return null;
    }
    for (final entry in _aliases.entries) {
      if (entry.value.contains(match[1])) {
        return (entry.key, int.tryParse(match[2]!));
      }
    }
    return null;
  }

  static RegExpMatch? _parseChord(String chord) {
    if (chord.endsWith(',') || chord.endsWith('-') || chord.contains('-/')) {
      return null;
    }
    final match = _chord.firstMatch(chord);
    if (match == null) return null;
    final quality = (match[3] ?? '') + (match[4] ?? '');
    return _quality.hasMatch(quality) ? match : null;
  }

  static int? pitchClass(String note) {
    if (note.isEmpty || note.length > 2) return null;
    final root = _roots[note[0].toUpperCase()];
    if (root == null || note.length == 1) return root;
    return switch (note[1]) {
      '#' || '♯' => (root + 1) % 12,
      'b' || '♭' => (root - 1) % 12,
      _ => null,
    };
  }

  static String transposeChord(String chord, int semitones, {bool? flats}) {
    final match = _parseChord(chord);
    if (match == null || semitones % 12 == 0) return chord;
    final pitch = (pitchClass(match[1]! + match[2]!)! + semitones) % 12;
    final accidental = match[2]!;
    final preferFlats =
        flats ??
        (accidental == 'b' ||
            accidental == '♭' ||
            (accidental.isEmpty &&
                (match[1]!.toUpperCase() == 'F' ||
                    const {1, 3, 8, 10}.contains(pitch))));
    final names = preferFlats ? _flat : _sharp;
    final root = names[pitch];
    final bass = match[5];
    return root +
        (match[3] ?? '') +
        (match[4] ?? '') +
        (bass == null ? '' : '/${names[(pitchClass(bass)! + semitones) % 12]}');
  }

  static String toNashville(String chord, String key) {
    final match = _parseChord(chord);
    final tonic = pitchClass(key);
    if (match == null || tonic == null) return chord;
    final root = _degrees[(pitchClass(match[1]! + match[2]!)! - tonic) % 12];
    final bass = match[5];
    return root +
        (match[3] ?? '') +
        (match[4] ?? '') +
        (bass == null ? '' : '/${_degrees[(pitchClass(bass)! - tonic) % 12]}');
  }

  static LyricSheet parse(
    String source, {
    required int totalBars,
    Meter meter = const Meter(4, 4),
    String progression = '',
  }) {
    if (totalBars < 1) throw ArgumentError.value(totalBars, 'totalBars');
    final blocks = <_Block>[];
    var block = _Block();
    List<ChordAnchor>? pending;
    void finish() {
      if (pending != null) {
        block.bars.add([for (final chord in pending!) chord.chord]);
        pending = null;
      }
      if (block.kind != null ||
          block.lines.isNotEmpty ||
          block.bars.isNotEmpty) {
        blocks.add(block);
      }
      block = _Block();
    }

    final sourceLines = source.replaceAll('\r', '').split('\n');
    for (final (index, raw) in sourceLines.indexed) {
      final line = raw.trim();
      final header = _header(
        line,
        paragraphStart:
            index == 0 ||
            sourceLines[index - 1].trim().isEmpty ||
            (sourceLines[index - 1].trimLeft().startsWith('|') &&
                _grid(sourceLines[index - 1]).isNotEmpty),
        hasBody:
            index + 1 < sourceLines.length &&
            sourceLines[index + 1].trim().isNotEmpty,
      );
      if (header != null) {
        finish();
        block = _Block(header.$1, header.$2);
        continue;
      }
      if (line.isEmpty) {
        if (block.kind == null ||
            block.lines.isNotEmpty ||
            block.bars.isNotEmpty) {
          finish();
        }
        continue;
      }
      final grid = RegExp(r'\||\s+[-–—]\s+').hasMatch(line)
          ? _grid(line)
          : const <List<String>>[];
      if (grid.isNotEmpty) {
        block.bars.addAll(grid);
        continue;
      }
      final tokens = _tokens.allMatches(raw).toList();
      if (tokens.every((token) => _parseChord(token[0]!) != null)) {
        if (pending != null) {
          block.bars.add([for (final chord in pending!) chord.chord]);
        }
        pending = [
          for (final token in tokens) (column: token.start, chord: token[0]!),
        ];
        continue;
      }
      final anchors = <ChordAnchor>[...?pending];
      pending = null;
      final text = StringBuffer();
      var offset = 0;
      for (final chord in RegExp(r'\[([^\]]+)\]').allMatches(raw)) {
        if (_parseChord(chord[1]!) == null) continue;
        text.write(raw.substring(offset, chord.start));
        anchors.add((column: text.length, chord: chord[1]!));
        offset = chord.end;
      }
      text.write(raw.substring(offset));
      block.lines.add((text: text.toString().trimRight(), chords: anchors));
    }
    finish();
    final fingerprints = [for (final draft in blocks) draft.fingerprint];
    final repetitions = <String, int>{};
    for (final fingerprint in fingerprints.where((value) => value.isNotEmpty)) {
      repetitions.update(fingerprint, (value) => value + 1, ifAbsent: () => 1);
    }
    final preFingerprints = <String>{
      for (final (i, fingerprint) in fingerprints.indexed)
        if (i + 1 < blocks.length &&
            (repetitions[fingerprint] ?? 0) > 1 &&
            fingerprint != fingerprints[i + 1] &&
            (repetitions[fingerprints[i + 1]] ?? 0) > 1 &&
            fingerprints.indexed
                .where((entry) => entry.$2 == fingerprint)
                .every(
                  (entry) =>
                      entry.$1 + 1 < blocks.length &&
                      fingerprints[entry.$1 + 1] == fingerprints[i + 1],
                ))
          fingerprint,
    };
    final chorusIndices = [
      for (final (i, draft) in blocks.indexed)
        if (draft.kind == SectionKind.chorus ||
            (draft.kind == null &&
                (repetitions[fingerprints[i]] ?? 0) > 1 &&
                !preFingerprints.contains(fingerprints[i])))
          i,
    ];
    final sections = <SongSection>[];
    final lines = <LyricLine>[];
    final chords = <BarChord>[];
    final barChart = <BarChord>[];
    final totalWeight = blocks.fold(0, (sum, draft) => sum + draft.weight);
    var used = 0, previousEnd = 0, verse = 0;
    for (final (i, draft) in blocks.indexed) {
      final kind =
          draft.kind ??
          (preFingerprints.contains(fingerprints[i])
              ? SectionKind.preChorus
              : _infer(i, blocks, chorusIndices));
      final number = kind == SectionKind.verse
          ? (draft.number ?? verse + 1)
          : draft.number;
      if (kind == SectionKind.verse) verse = math.max(verse, number!);
      final start = math.min(totalBars, previousEnd + 1);
      used += draft.weight;
      final end = math.min(
        blocks.length <= totalBars
            ? totalBars - (blocks.length - i - 1)
            : totalBars,
        math.max(start, (used * totalBars / totalWeight).round()),
      );
      previousEnd = end;
      sections.add(
        SongSection(
          kind,
          kind == SectionKind.verse
              ? '$number절'
              : kind.label + (number == null ? '' : ' $number'),
          start,
          end,
        ),
      );
      final pulses = (end - start + 1) * meter.pulses;
      for (final (lineIndex, line) in draft.lines.indexed) {
        final pulse = lineIndex * pulses ~/ draft.lines.length;
        final bar = start + pulse ~/ meter.pulses;
        final beat = (pulse % meter.pulses) * meter.pulse;
        lines.add(
          LyricLine(line.text, bar, beat, List.unmodifiable(line.chords), i),
        );
        for (final (index, anchor) in line.chords.indexed) {
          chords.add((
            bar: bar,
            beat: beat + index * (meter.pulse / line.chords.length),
            chord: anchor.chord,
          ));
        }
      }
      barChart.addAll(_place(draft.bars, start, end, meter));
    }
    chords.addAll(barChart);
    if (progression.trim().isNotEmpty) {
      final grid = progression.split('\n').expand(_grid).toList();
      if (grid.isNotEmpty) {
        barChart
          ..clear()
          ..addAll(_place(grid, 1, totalBars, meter));
        chords
          ..clear()
          ..addAll(barChart);
        for (final (i, line) in lines.indexed) {
          final start = (line.bar - 1) * meter.barBeats + line.beat;
          final next = i + 1 < lines.length ? lines[i + 1] : null;
          final end = next == null
              ? totalBars * meter.barBeats
              : (next.bar - 1) * meter.barBeats + next.beat;
          final span = math.max(meter.pulse, end - start);
          final anchors = <ChordAnchor>[];
          for (final chord in barChart) {
            final time = (chord.bar - 1) * meter.barBeats + chord.beat;
            if (time >= start && time < start + span) {
              anchors.add((
                column: ((time - start) / span * line.text.length).floor(),
                chord: chord.chord,
              ));
            }
          }
          if (anchors.isEmpty) {
            final carried = barChart
                .where(
                  (chord) =>
                      (chord.bar - 1) * meter.barBeats + chord.beat <= start,
                )
                .lastOrNull;
            if (carried != null) anchors.add((column: 0, chord: carried.chord));
          }
          lines[i] = LyricLine(
            line.text,
            line.bar,
            line.beat,
            List.unmodifiable(anchors),
            line.sectionIndex,
          );
        }
      }
    }
    chords.sort(
      (a, b) =>
          a.bar == b.bar ? a.beat.compareTo(b.beat) : a.bar.compareTo(b.bar),
    );
    return LyricSheet(
      sections: List.unmodifiable(sections),
      lines: List.unmodifiable(lines),
      chords: List.unmodifiable(chords),
      barChart: List.unmodifiable(barChart),
      warnings: [if (blocks.length > totalBars) '마디 부족 · 일부 섹션 마디가 겹칩니다'],
    );
  }

  static SectionKind _infer(
    int index,
    List<_Block> blocks,
    List<int> choruses,
  ) {
    if (choruses.contains(index)) return SectionKind.chorus;
    if (blocks[index].lines.isEmpty) {
      return index == 0
          ? SectionKind.intro
          : index == blocks.length - 1
          ? SectionKind.outro
          : SectionKind.interlude;
    }
    if (choruses.length >= 3 &&
        index > choruses[choruses.length - 2] &&
        index + 1 == choruses.last &&
        blocks[index].lines.length >= blocks[choruses.last].lines.length &&
        index - choruses[choruses.length - 2] == 1) {
      return SectionKind.bridge;
    }
    if (index > 0 &&
        choruses.contains(index + 1) &&
        blocks[index].lines.length < blocks[index - 1].lines.length) {
      return SectionKind.preChorus;
    }
    return SectionKind.verse;
  }

  static List<List<String>> _grid(String line) {
    final separators = RegExp(r'\||\s+[-–—]\s+');
    var content = line.trim();
    if (content.startsWith('|')) content = content.substring(1);
    if (content.endsWith('|')) {
      content = content.substring(0, content.length - 1);
    }
    final groups = content
        .split(separators)
        .map(
          (value) => value.trim().isEmpty
              ? <String>[]
              : value.trim().split(RegExp(r'\s+')),
        )
        .toList();
    if ((groups.every((group) => group.isEmpty) && !line.contains('|')) ||
        !groups
            .expand((bar) => bar)
            .every((chord) => _parseChord(chord) != null)) {
      return [];
    }
    return separators.hasMatch(line)
        ? groups
        : [
            for (final chord in groups.single) [chord],
          ];
  }

  static List<BarChord> _place(
    List<List<String>> grid,
    int start,
    int end,
    Meter meter,
  ) => [
    for (final (i, bar) in grid.indexed)
      if (start + i <= end)
        for (final (j, chord) in bar.indexed)
          (bar: start + i, beat: j * meter.barBeats / bar.length, chord: chord),
  ];

  static List<BarChord> parseProgression(
    String source,
    int totalBars,
    Meter meter,
  ) => _place(source.split('\n').expand(_grid).toList(), 1, totalBars, meter);

  static LyricSheet tapSync(
    LyricSheet sheet,
    int lineIndex,
    int bar,
    double beat, {
    bool moveSectionStart = false,
  }) {
    if (lineIndex < 0 || lineIndex >= sheet.lines.length) return sheet;
    final lines = sheet.lines.toList();
    final original = lines[lineIndex];
    lines[lineIndex] = original.at(bar, beat);
    final sections = sheet.sections.toList();
    final sectionIndex =
        original.sectionIndex ??
        sections.indexWhere((section) => section.contains(original.bar));
    if (moveSectionStart &&
        sectionIndex >= 0 &&
        sectionIndex < sections.length &&
        !lines
            .take(lineIndex)
            .any(
              (line) =>
                  (line.sectionIndex ??
                      sections.indexWhere((s) => s.contains(line.bar))) ==
                  sectionIndex,
            )) {
      final section = sections[sectionIndex];
      final lower = sectionIndex == 0
          ? 1
          : sections[sectionIndex - 1].startBar + 1;
      if (lower <= section.endBar) {
        final start = bar.clamp(lower, section.endBar).toInt();
        sections[sectionIndex] = SongSection(
          section.kind,
          section.label,
          start,
          section.endBar,
        );
        if (sectionIndex > 0) {
          final previous = sections[sectionIndex - 1];
          sections[sectionIndex - 1] = SongSection(
            previous.kind,
            previous.label,
            previous.startBar,
            start - 1,
          );
        }
      }
    }
    return LyricSheet(
      sections: List.unmodifiable(sections),
      lines: List.unmodifiable(lines),
      chords: sheet.chords,
      warnings: sheet.warnings,
      barChart: sheet.barChart,
    );
  }
}
