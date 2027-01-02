import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../core/key_detector.dart';
import '../core/midi_parser.dart';
import '../core/console_controller.dart';
import '../core/intro_timeline.dart';
import '../core/lyrics_section_engine.dart';
import '../core/setlist_models.dart';

class RehearsalEditor extends StatefulWidget {
  const RehearsalEditor({super.key, required this.controller});
  final ConsoleController controller;
  @override
  State<RehearsalEditor> createState() => _RehearsalEditorState();
}

class _RehearsalEditorState extends State<RehearsalEditor> {
  ConsoleController get c => widget.controller;
  late final lyrics = TextEditingController(text: _sheetText(c.song.sheet));
  late final title = TextEditingController(text: c.song.title);
  late final keyName = TextEditingController(text: c.song.key);
  late final bpm = TextEditingController(text: c.song.bpm.toString());
  late final bars = TextEditingController(text: c.song.totalBars.toString());
  late final meter = TextEditingController(
    text: '${c.song.meter.numerator}/${c.song.meter.denominator}',
  );
  final progression = TextEditingController();
  late final mr = TextEditingController(text: c.song.audio.mrPath);
  late final vocal = TextEditingController(text: c.song.audio.vocalPath);
  late final ar = TextEditingController(text: c.song.audio.arPath);
  late final offset = TextEditingController(
    text: c.song.audio.offset.inMilliseconds.toString(),
  );
  late final midi = TextEditingController(text: c.song.midiPath);
  late final sf2 = TextEditingController(text: c.song.soundFontPath);
  final track = TextEditingController();
  late var source = c.song.source;
  ChannelBus mappedBus = ChannelBus.piano;
  late bool aligned = c.song.audio.aligned;
  late double startVocal = c.song.startVocal;
  int syncLine = 0;
  int? syncedLine;
  final syncHistory = <({LyricSheet sheet, int cursor, int? selected})>[];
  String root = 'C', accidental = '', quality = '', bass = '';
  String? feedback;

  String _sheetText(LyricSheet sheet) {
    final text = StringBuffer();
    final chart = sheet.barChart ?? sheet.chords;
    final writtenLines = <int>{};
    final writtenBars = <int>{};
    void writeChart(int start, int end) {
      final selected = chart
          .where(
            (chord) =>
                chord.bar >= start &&
                chord.bar <= end &&
                !writtenBars.contains(chord.bar),
          )
          .toList();
      if (selected.isEmpty) return;
      final last = selected
          .map((chord) => chord.bar)
          .reduce((a, b) => a > b ? a : b);
      final cells = [
        for (var bar = start; bar <= last; bar++)
          selected
              .where((chord) => chord.bar == bar)
              .map((chord) => chord.chord)
              .join(' '),
      ];
      writtenBars.addAll(selected.map((chord) => chord.bar));
      text.writeln('| ${cells.join(' | ')} |');
    }

    for (final (index, section) in sheet.sections.indexed) {
      text.writeln('[${section.label}]');
      writeChart(section.startBar, section.endBar);
      for (final (i, line) in sheet.lines.indexed) {
        if ((line.sectionIndex == index ||
                (line.sectionIndex == null && section.contains(line.bar))) &&
            writtenLines.add(i)) {
          text.writeln(_lineText(line));
        }
      }
      text.writeln();
    }
    for (final (i, line) in sheet.lines.indexed) {
      if (!writtenLines.contains(i)) text.writeln(_lineText(line));
    }
    writeChart(1, c.song.totalBars);
    return text.toString().trim();
  }

  String _lineText(LyricLine line) {
    var result = line.text;
    final anchors = line.chords.toList()
      ..sort((a, b) => b.column.compareTo(a.column));
    for (final anchor in anchors) {
      final column = anchor.column.clamp(0, line.text.length);
      result = result.replaceRange(column, column, '[${anchor.chord}]');
    }
    return result;
  }

  void _appendSection(SectionKind kind) {
    final value = lyrics.text;
    final cursor = lyrics.selection.isValid
        ? lyrics.selection.end
        : value.length;
    final insert = '\n[${kind.label}]\n';
    final updated = value.replaceRange(cursor, cursor, insert);
    lyrics.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: cursor + insert.length),
    );
  }

  void _match() {
    if (lyrics.text.trim().isEmpty && progression.text.trim().isEmpty) {
      setState(() => feedback = '가사 또는 코드 진행을 입력하세요');
      return;
    }
    final sheet = LyricsSectionEngine.parse(
      lyrics.text,
      totalBars: c.song.totalBars,
      meter: c.song.meter,
      progression: progression.text,
    );
    c.editSong(c.song.copyWith(sheet: sheet));
    setState(() {
      syncLine = 0;
      syncedLine = null;
      syncHistory.clear();
      feedback =
          '${sheet.sections.length}개 섹션 · ${sheet.lines.length}줄 · ${sheet.chords.length}개 코드 매칭';
    });
  }

  void _tapSync() {
    final sheet = c.song.sheet;
    if (syncLine >= sheet.lines.length) return;
    _applySync(syncLine, c.bar, c.beat, advance: true);
  }

  void _applySync(int line, int bar, double beat, {bool advance = false}) {
    final sheet = c.song.sheet;
    syncHistory.add((sheet: sheet, cursor: syncLine, selected: syncedLine));
    if (syncHistory.length > 32) syncHistory.removeAt(0);
    c.editSong(
      c.song.copyWith(
        sheet: LyricsSectionEngine.tapSync(
          sheet,
          line,
          bar,
          beat,
          moveSectionStart: true,
        ),
      ),
    );
    setState(() {
      if (advance) syncLine++;
      syncedLine = line;
      feedback =
          '$bar마디 ${beat ~/ c.song.meter.pulse + 1}박에 ${line + 1}번째 줄을 맞췄습니다';
    });
  }

  void _undoSync() {
    if (syncHistory.isEmpty) return;
    final previous = syncHistory.removeLast();
    c.editSong(c.song.copyWith(sheet: previous.sheet));
    setState(() {
      syncLine = previous.cursor;
      syncedLine = previous.selected;
      feedback = '이전 싱크를 되돌렸습니다';
    });
  }

  void _nudge(int direction) {
    final index = syncedLine;
    if (index == null || index >= c.song.sheet.lines.length) return;
    final line = c.song.sheet.lines[index];
    final meter = c.song.meter;
    final pulses =
        ((line.bar - 1) * meter.pulses +
                (line.beat / meter.pulse).floor() +
                direction)
            .clamp(0, c.song.totalBars * meter.pulses - 1);
    _applySync(
      index,
      pulses ~/ meter.pulses + 1,
      (pulses % meter.pulses) * meter.pulse,
    );
  }

  void _insertChord() {
    final chord = root + accidental + quality + (bass.isEmpty ? '' : '/$bass');
    final value = progression.text;
    final selection = progression.selection;
    final start = selection.isValid ? selection.start : value.length;
    final end = selection.isValid ? selection.end : value.length;
    final insert =
        start == end && start == value.length && value.trim().isNotEmpty
        ? (value.trimRight().endsWith('|') ? ' $chord |' : ' - $chord')
        : chord;
    progression.value = TextEditingValue(
      text: value.replaceRange(start, end, insert),
      selection: TextSelection.collapsed(offset: start + insert.length),
    );
  }

  Widget _chordKeys() => Wrap(
    spacing: 6,
    runSpacing: 2,
    children: [
      for (final note in ['C', 'D', 'E', 'F', 'G', 'A', 'B'])
        ChoiceChip(
          label: Text(note),
          selected: root == note,
          onSelected: (_) => setState(() => root = note),
        ),
      for (final mark in ['#', 'b'])
        FilterChip(
          label: Text(mark),
          selected: accidental == mark,
          onSelected: (selected) =>
              setState(() => accidental = selected ? mark : ''),
        ),
      for (final modifier in ['m', '7', 'maj7', 'sus4', 'add9'])
        FilterChip(
          label: Text(modifier),
          selected: quality == modifier,
          onSelected: (selected) =>
              setState(() => quality = selected ? modifier : ''),
        ),
      DropdownButton<String>(
        value: bass,
        items: [
          const DropdownMenuItem(value: '', child: Text('/베이스')),
          for (final note in [
            'C',
            'C#',
            'Db',
            'D',
            'Eb',
            'E',
            'F',
            'F#',
            'Gb',
            'G',
            'Ab',
            'A',
            'Bb',
            'B',
          ])
            DropdownMenuItem(value: note, child: Text('/$note')),
        ],
        onChanged: (value) => setState(() => bass = value ?? ''),
      ),
      OutlinedButton(onPressed: _insertChord, child: const Text('코드 넣기')),
    ],
  );

  bool _analyzingMidi = false;

  Future<void> _analyzeMidi() async {
    final path = midi.text.trim();
    final id = c.song.id;
    setState(() => _analyzingMidi = true);
    try {
      final result = await compute(_readMidiSummary, path);
      if (!mounted ||
          c.song.id != id ||
          c.mode != ConsoleMode.rehearsal ||
          source != SongSource.midiBand ||
          midi.text.trim() != path) {
        return;
      }
      final (tempo, time, length, key, mapping) = result;
      bpm.text = '$tempo';
      meter.text = '${time.numerator}/${time.denominator}';
      bars.text = '$length';
      final detected = key ?? c.song.key;
      keyName.text = detected;
      c.editSong(
        c.song.copyWith(
          source: source,
          midiPath: path,
          soundFontPath: sf2.text.trim(),
          bpm: tempo,
          meter: time,
          totalBars: length,
          key: detected,
          trackMapping: mapping,
          sheet: LyricsSectionEngine.parse(
            lyrics.text,
            totalBars: length,
            meter: time,
            progression: progression.text,
          ),
        ),
      );
      setState(
        () => feedback = 'MIDI 자동 분석 완료 · $tempo BPM · $length마디 · $detected',
      );
    } on Exception {
      if (mounted) {
        setState(() => feedback = 'MIDI를 읽을 수 없어요. 로컬 경로와 파일 형식을 확인하세요.');
      }
    } finally {
      if (mounted) setState(() => _analyzingMidi = false);
    }
  }

  void _saveSource() {
    final tempo = int.tryParse(bpm.text.trim());
    final length = int.tryParse(bars.text.trim());
    final signature = meter.text.trim().split('/').map(int.tryParse).toList();
    final name = title.text.trim();
    final key = keyName.text.trim();
    if (name.isEmpty ||
        LyricsSectionEngine.pitchClass(key) == null ||
        tempo == null ||
        tempo < 45 ||
        tempo > 180 ||
        length == null ||
        length < 1 ||
        length > 999 ||
        signature.length != 2 ||
        signature.first == null ||
        signature.first! < 1 ||
        ![2, 4, 8, 16].contains(signature.last)) {
      setState(() => feedback = '곡명, 키, BPM(45–180), 마디 수와 박자표를 확인하세요');
      return;
    }
    final original = c.song;
    final time =
        signature.first == original.meter.numerator &&
            signature.last == original.meter.denominator
        ? original.meter
        : Meter(signature.first!, signature.last!);
    final sheet = time == original.meter && length == original.totalBars
        ? original.sheet
        : LyricsSectionEngine.parse(
            lyrics.text,
            totalBars: length,
            meter: time,
            progression: progression.text,
          );
    final song = original.copyWith(
      title: name,
      key: key,
      bpm: tempo,
      totalBars: length,
      meter: time,
      sheet: sheet,
    );
    if (source == SongSource.midiBand) {
      c.editSong(
        song.copyWith(
          source: source,
          midiPath: midi.text.trim(),
          soundFontPath: sf2.text.trim(),
        ),
      );
    } else {
      final milliseconds = int.tryParse(offset.text.trim());
      if (milliseconds == null) {
        setState(() => feedback = '보컬 오프셋을 밀리초 정수로 입력하세요');
        return;
      }
      c.editSong(
        song.copyWith(
          source: source,
          audio: AudioPair(
            mrPath: mr.text.trim(),
            vocalPath: vocal.text.trim(),
            arPath: ar.text.trim(),
            aligned: aligned,
            offset: Duration(milliseconds: milliseconds),
          ),
          startVocal: startVocal,
        ),
      );
    }
    setState(() => feedback = '현재 곡 설정을 적용했습니다');
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(12),
    children: [
      _card('가사 · 섹션 · 코드 빠른 매칭', [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final kind in SectionKind.values)
              ActionChip(
                label: Text(kind.label),
                onPressed: () => _appendSection(kind),
              ),
          ],
        ),
        _chordKeys(),
        const SizedBox(height: 8),
        TextField(
          controller: lyrics,
          minLines: 4,
          maxLines: 9,
          decoration: const InputDecoration(
            labelText: '가사 / ChordPro / 코드-가사 두 줄',
            alignLabelWithHint: true,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: progression,
          minLines: 1,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: '코드 진행 편집',
            hintText: '| G | D/F# | Em7 | C |',
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton(onPressed: _match, child: const Text('자동 인식 & 매칭')),
            OutlinedButton(
              onPressed: syncHistory.isEmpty ? null : _undoSync,
              child: const Text('이전 줄 되돌리기'),
            ),
            OutlinedButton(
              onPressed: syncedLine == null ? null : () => _nudge(-1),
              child: const Text('-1박'),
            ),
            OutlinedButton(
              onPressed: syncedLine == null ? null : () => _nudge(1),
              child: const Text('+1박'),
            ),
          ],
        ),
        SizedBox(
          width: double.infinity,
          height: 64,
          child: FilledButton.tonal(
            onPressed:
                c.playing &&
                    !c.countingIn &&
                    syncLine < c.song.sheet.lines.length
                ? _tapSync
                : null,
            child: Text('TAP SYNC (${syncLine + 1}줄)'),
          ),
        ),
        for (final warning in c.song.sheet.warnings) Text(warning),
        if (feedback != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(feedback!),
          ),
        for (final section in c.song.sheet.sections)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              '${section.label} · ${section.startBar}–${section.endBar}마디',
            ),
          ),
      ]),
      _card('오늘 출석 악기 · 수동 뮤트', [
        Wrap(
          spacing: 8,
          children: [
            for (final bus in ChannelBus.values)
              FilterChip(
                label: Text(bus.name),
                selected: c.channels[bus]!.muted,
                selectedColor: const Color(0xff702f35),
                avatar: c.channels[bus]!.muted
                    ? const Icon(Icons.lock, size: 16)
                    : null,
                onSelected: (value) => c.setChannel(bus, mute: value),
              ),
          ],
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final bus in ChannelBus.values)
              FilterChip(
                label: Text('${bus.name} Solo'),
                selected: c.channels[bus]!.solo,
                onSelected: (value) => c.setChannel(bus, solo: value),
              ),
          ],
        ),
      ]),
      _card('재생 소스 · MR/AR 페어', [
        _field(title, '곡명'),
        _field(keyName, '원곡 키 (예: G, Bb)'),
        _field(bpm, 'BPM'),
        _field(bars, '전체 마디 수'),
        _field(meter, '박자표 (예: 4/4, 6/8)'),
        DropdownButton<SongSource>(
          value: source,
          items: const [
            DropdownMenuItem(
              value: SongSource.audioTrack,
              child: Text('음원 반주'),
            ),
            DropdownMenuItem(value: SongSource.midiBand, child: Text('어플 밴드')),
          ],
          onChanged: (value) => setState(() => source = value!),
        ),
        if (source == SongSource.audioTrack) ...[
          _field(mr, 'MR 로컬 경로'),
          _field(vocal, '보컬 스템 로컬 경로'),
          _field(ar, 'AR 믹스 로컬 경로'),
          _field(offset, '보컬 오프셋 (ms)'),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('MR·보컬/AR 정렬 확인'),
            value: aligned,
            onChanged: (value) => setState(() => aligned = value ?? false),
          ),
          Text('곡 시작 보컬 ${(startVocal * 100).round()}%'),
          Slider(
            value: startVocal,
            onChanged: (value) => setState(() => startVocal = value),
          ),
        ] else ...[
          _field(midi, 'MIDI 로컬 경로'),
          OutlinedButton(
            onPressed: _analyzingMidi ? null : _analyzeMidi,
            child: const Text('MIDI 자동 분석'),
          ),
          _field(sf2, 'SF2 로컬 경로'),
        ],
        FilledButton(onPressed: _saveSource, child: const Text('소스 설정 적용')),
        if (!c.readiness.ready) ...c.readiness.issues.map(Text.new),
        ...c.readiness.warnings.map(Text.new),
      ]),
      if (c.song.source == SongSource.midiBand)
        _card('MIDI 트랙 매핑', [
          for (final entry in c.song.trackMapping.entries)
            ListTile(
              title: Text('트랙 ${entry.key + 1} · ${entry.value.name}'),
              trailing: IconButton(
                tooltip: '매핑 해제',
                icon: const Icon(Icons.link_off),
                onPressed: () {
                  c.editSong(
                    c.song.copyWith(
                      trackMapping: {...c.song.trackMapping}..remove(entry.key),
                    ),
                  );
                },
              ),
            ),
          _field(track, '트랙 번호 (1부터)'),
          DropdownButton<ChannelBus>(
            value: mappedBus,
            items: [
              for (final bus in ChannelBus.values)
                DropdownMenuItem(value: bus, child: Text(bus.name)),
            ],
            onChanged: (value) => setState(() => mappedBus = value!),
          ),
          OutlinedButton(
            onPressed: () {
              final number = int.tryParse(track.text.trim());
              if (number == null || number < 1) {
                setState(() => feedback = '트랙 번호를 1 이상으로 입력하세요');
                return;
              }
              c.editSong(
                c.song.copyWith(
                  trackMapping: {...c.song.trackMapping, number - 1: mappedBus},
                ),
              );
            },
            child: const Text('매핑 적용'),
          ),
        ]),
      _card('셋리스트 순서', [
        OutlinedButton.icon(
          onPressed: () => c.addSong(
            SetlistSong(
              id: DateTime.now().microsecondsSinceEpoch.toString(),
              title: '새 곡',
            ),
          ),
          icon: const Icon(Icons.add),
          label: const Text('곡 추가'),
        ),
        for (final (index, song) in c.songs.indexed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            selected: index == c.index,
            title: Text(song.title),
            onTap: () => c.moveSong(index - c.index),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '위로',
                  onPressed: index > 0
                      ? () => c.reorder(index, index - 1)
                      : null,
                  icon: const Icon(Icons.arrow_upward),
                ),
                IconButton(
                  tooltip: '아래로',
                  onPressed: index + 1 < c.songs.length
                      ? () => c.reorder(index, index + 1)
                      : null,
                  icon: const Icon(Icons.arrow_downward),
                ),
              ],
            ),
          ),
      ]),
    ],
  );

  Widget _field(TextEditingController controller, String label) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: TextField(
      controller: controller,
      decoration: InputDecoration(labelText: label),
    ),
  );
  Widget _card(String title, List<Widget> children) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );
  @override
  void dispose() {
    for (final field in [
      lyrics,
      title,
      keyName,
      bpm,
      bars,
      meter,
      progression,
      mr,
      vocal,
      ar,
      offset,
      midi,
      sf2,
      track,
    ]) {
      field.dispose();
    }
    super.dispose();
  }
}

(int, Meter, int, String?, Map<int, ChannelBus>) _readMidiSummary(String path) {
  final file = File(path).openSync();
  try {
    final size = file.lengthSync();
    if (size > MidiParser.maxBytes) throw const FormatException('MIDI size');
    final result = MidiParser.parse(file.readSync(size));
    return (
      result.initialBpm,
      result.meter,
      result.totalBars,
      KeyDetector.detect(result.notes)?.best.name,
      result.trackMapping,
    );
  } finally {
    file.closeSync();
  }
}
