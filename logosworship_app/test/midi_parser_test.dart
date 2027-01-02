import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logosworship_app/core/console_controller.dart';
import 'package:logosworship_app/core/key_detector.dart';
import 'package:logosworship_app/core/midi_parser.dart';
import 'package:logosworship_app/core/setlist_models.dart';
import 'package:logosworship_app/ui/rehearsal_editor.dart';

List<int> track(List<int> data) => [
  0x4d,
  0x54,
  0x72,
  0x6b,
  0,
  0,
  data.length >> 8,
  data.length & 255,
  ...data,
];

Uint8List midiFixture() {
  final name = utf8.encode('한글 템포');
  return Uint8List.fromList([
    0x4d,
    0x54,
    0x68,
    0x64,
    0,
    0,
    0,
    6,
    0,
    1,
    0,
    4,
    0,
    96,
    ...track([
      0,
      255,
      3,
      name.length,
      ...name,
      0,
      255,
      0x51,
      3,
      7,
      0xa1,
      0x20,
      0x83,
      0,
      255,
      0x51,
      3,
      9,
      0x27,
      0xc0,
      0,
      255,
      0x58,
      4,
      3,
      2,
      24,
      8,
      0x82,
      0x20,
      255,
      0x2f,
      0,
    ]),
    ...track([
      0,
      0xc0,
      0,
      0,
      0xb0,
      64,
      127,
      0,
      0x90,
      60,
      95,
      0,
      64,
      90,
      0,
      67,
      90,
      96,
      0x80,
      60,
      0,
      0,
      64,
      0,
      0,
      67,
      0,
      96,
      0xb0,
      64,
      0,
      0,
      255,
      0x2f,
      0,
    ]),
    ...track([0, 0xc9, 12, 0, 0x99, 36, 127, 96, 0x89, 36, 0, 0, 255, 0x2f, 0]),
    ...track([0, 0xc2, 90, 0, 0x92, 72, 90, 96, 0x82, 72, 0, 0, 255, 0x2f, 0]),
  ]);
}

void main() {
  test('SMF 1 템포·박자표·드럼·서스테인·트랙명과 키 감지', () {
    final result = MidiParser.parse(midiFixture());
    expect(result.trackNames.first, '한글 템포');
    expect(result.initialBpm, 120);
    expect(result.tempos.map((item) => item.tick), [0, 384]);
    expect(result.timeSignatures.map((item) => item.meter.numerator), [4, 3]);
    expect(result.totalBars, 2);
    expect(result.sustainChanges.map((item) => item.value), [127, 0]);
    expect(result.notes.firstWhere((note) => note.midi == 60).durationBeats, 2);
    expect(
      result.notes.singleWhere((note) => note.channel == 9).percussion,
      true,
    );
    expect(result.trackMapping, {
      1: ChannelBus.piano,
      2: ChannelBus.drums,
      3: ChannelBus.pad,
    });
    expect(KeyDetector.detect(result.notes)?.best.name, 'C');
    expect(
      () =>
          MidiParser.parse(Uint8List.fromList(midiFixture().take(40).toList())),
      throwsFormatException,
    );
  });

  test('GM 폴백과 SMF 0을 지원한다', () {
    for (final program in [8, 15, 56, 79, 80, 87, 96, 127]) {
      expect(MidiParser.busForProgram(0, program), ChannelBus.keys2);
    }
    expect(MidiParser.busForProgram(0, 88), ChannelBus.pad);
    final bytes = Uint8List.fromList([
      0x4d,
      0x54,
      0x68,
      0x64,
      0,
      0,
      0,
      6,
      0,
      0,
      0,
      1,
      0,
      96,
      ...track([0, 0xc3, 25, 0, 0x93, 60, 100, 96, 60, 0, 0, 255, 0x2f, 0]),
    ]);
    expect(MidiParser.parse(bytes).trackMapping[0], ChannelBus.guitar);
  });

  testWidgets('리허설에서 MIDI 자동 분석 결과를 곡 설정에 반영한다', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late Directory directory;
    late File file;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'logosworship-midi-test-',
      );
      file = await File(
        '${directory.path}/fixture.mid',
      ).writeAsBytes(midiFixture());
    });
    addTearDown(() => directory.delete(recursive: true));
    final c = ConsoleController(SimulatedAudioBackend(), [
      SetlistSong(
        id: 'a',
        title: 'A',
        source: SongSource.midiBand,
        midiPath: file.path,
      ),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: RehearsalEditor(controller: c)),
      ),
    );
    final button = find.text('MIDI 자동 분석');
    await tester.scrollUntilVisible(
      button,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final result = c.changes.firstWhere((_) => c.song.bpm == 120);
      await tester.tap(button);
      await result.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(c.song.totalBars, 2);
    expect(c.song.trackMapping[2], ChannelBus.drums);
  });
}
