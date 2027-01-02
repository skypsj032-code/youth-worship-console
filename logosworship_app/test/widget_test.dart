import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logosworship_app/core/console_controller.dart';
import 'package:logosworship_app/core/lyrics_section_engine.dart';
import 'package:logosworship_app/core/setlist_models.dart';
import 'package:logosworship_app/main.dart';
import 'package:logosworship_app/ui/worship_console.dart';

class _TrimmableAudio extends SimulatedAudioBackend {
  int trims = 0;
  @override
  void onMemoryPressure() => trims++;
}

void main() {
  testWidgets('40ms 재생 틱은 Scaffold를 유지하고 백그라운드에서는 멈춘다', (tester) async {
    final audio = _TrimmableAudio();
    final c = ConsoleController(audio, [
      const SetlistSong(
        id: 'a',
        title: 'A',
        sheet: LyricSheet(lines: [LyricLine('첫 줄', 1, 0)]),
      ),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(LogosWorshipApp(controller: c));
    await tester.tap(find.text('라이브 모드'));
    await tester.pump();
    c.togglePlay();
    await tester.pump();
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    final before = c.playbackTick.value.position;
    await tester.pump(const Duration(milliseconds: 40));
    expect(c.playbackTick.value.position, greaterThan(before));
    expect(tester.widget<Scaffold>(find.byType(Scaffold)), same(scaffold));

    final dynamic state = tester.state(find.byType(WorshipConsole));
    expect(state.cachedSheet, isNotNull);
    expect(state.orderedLyrics, isNotEmpty);
    tester.binding.handleMemoryPressure();
    expect(state.cachedSheet, isNull);
    expect(state.orderedLyrics, isEmpty);
    expect(audio.trims, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final paused = c.playbackTick.value.position;
    await tester.pump(const Duration(milliseconds: 200));
    expect(c.playbackTick.value.position, paused);
    expect(audio.playing, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 80));
    expect(c.playbackTick.value.position, greaterThan(paused));
    expect(state.cachedSheet, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('태블릿에서 셋리스트 탭, 코드 예고와 3단 표시, 믹서 경고를 쓴다', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1050, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = ConsoleController(SimulatedAudioBackend(), [
      const SetlistSong(id: 'a', title: '첫 곡'),
      SetlistSong(
        id: 'b',
        title: '둘째 곡',
        totalBars: 4,
        sheet: LyricsSectionEngine.parse(
          '[벌스]\n[G]현재\n[후렴]\n[C]다음',
          totalBars: 4,
        ),
      ),
    ]);
    addTearDown(c.dispose);
    c.setChannel(ChannelBus.drums, mute: true);
    await tester.pumpWidget(LogosWorshipApp(controller: c));
    await tester.tap(find.text('라이브 모드'));
    await tester.pump();
    await tester.tap(find.widgetWithText(ListTile, '둘째 곡'));
    await tester.pump();
    expect(c.song.id, 'b');
    c.togglePlay();
    c.changeKey(1);
    await tester.pump();
    expect(find.text('↑+1'), findsOneWidget);
    await tester.tap(find.text('코드명'));
    await tester.pump();
    expect(find.text('1-4-5'), findsOneWidget);
    await tester.tap(find.text('1-4-5'));
    await tester.pump();
    expect(find.text('숨김'), findsOneWidget);
    expect(find.text('↑+1'), findsNothing);
    final mute = find.byTooltip('drums 뮤트');
    await tester.tap(mute);
    await tester.pump();
    expect(find.byKey(const Key('mixer-unmute-warning')), findsOneWidget);
    expect(c.channels[ChannelBus.drums]!.muted, true);
    await tester.longPress(mute);
    await tester.pump();
    expect(c.channels[ChannelBus.drums]!.muted, false);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('리허설 입력은 코드표와 이동한 가사를 보존하고 키패드를 제공한다', (tester) async {
    final sheet = LyricsSectionEngine.parse(
      '[벌스]\n[G]이동한 줄\n| G | D |\n[후렴]\n다음 줄',
      totalBars: 8,
    );
    final c = ConsoleController(SimulatedAudioBackend(), [
      SetlistSong(
        id: 'a',
        title: '편집 검증',
        totalBars: 8,
        sheet: LyricsSectionEngine.tapSync(sheet, 0, 8, 0),
      ),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(LogosWorshipApp(controller: c));
    final first = tester.widget<TextField>(find.byType(TextField).first);
    expect(first.controller!.text, contains('| G | D |'));
    expect(first.controller!.text.split('[코러스]').first, contains('이동한 줄'));
    final add = find.text('코드 넣기');
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pump();
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    final progression = fields.firstWhere(
      (field) => field.decoration?.labelText == '코드 진행 편집',
    );
    expect(progression.controller!.text, 'C');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('리허설에서 가사를 매칭하고 라이브에서 보컬 프리셋을 적용한다', (tester) async {
    final controller = ConsoleController(SimulatedAudioBackend(), [
      const SetlistSong(
        id: 'editor',
        title: '편집 검증',
        audio: AudioPair(mrPath: 'mr', vocalPath: 'voc', aligned: true),
      ),
    ]);
    addTearDown(controller.dispose);
    await tester.pumpWidget(LogosWorshipApp(controller: controller));
    await tester.enterText(
      find.byType(TextField).first,
      '[인]\n[G]첫 줄\n[후렴]\n[D/F#]다음 줄',
    );
    final match = find.text('자동 인식 & 매칭');
    await tester.ensureVisible(match);
    await tester.tap(match);
    await tester.pump();
    expect(controller.song.sheet.sections.map((section) => section.kind), [
      SectionKind.intro,
      SectionKind.chorus,
    ]);
    await tester.tap(find.text('라이브 모드'));
    await tester.pump();
    final guide = find.text('가이드');
    await tester.tap(guide);
    expect(controller.vocalTarget, .35);
    controller.advance(const Duration(milliseconds: 1750));
    await tester.pump();
    expect(controller.vocal, closeTo(.35, .001));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final size in [const Size(390, 844), const Size(1000, 700)]) {
    testWidgets('live controls and safe hold at $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = ConsoleController(SimulatedAudioBackend(), [
        const SetlistSong(
          id: 'a',
          title: '테스트 곡',
          audio: AudioPair(mrPath: 'mr', vocalPath: 'voc', aligned: true),
        ),
      ]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(LogosWorshipApp(controller: controller));
      expect(find.text('자동 인식 & 매칭'), findsOneWidget);
      controller.setChannel(ChannelBus.drums, solo: true);
      await tester.tap(find.text('라이브 모드'));
      await tester.pump();
      expect(controller.channels[ChannelBus.drums]!.solo, false);
      expect(find.text('자동 인식 & 매칭'), findsNothing);
      expect(find.text('Solo'), findsNothing);
      await tester.tap(find.text('재생'));
      await tester.pump();
      expect(controller.playing, true);
      await tester.tap(find.text('패드 꺼짐').hitTestable());
      await tester.pump();
      await tester.tap(find.text('반주 뮤트 (패드 유지)'));
      await tester.pump();
      expect(controller.backingMuted, true);
      expect(controller.padOn, true);
      final panic = find.byKey(const Key('panic-hold'));
      await tester.tap(panic);
      await tester.pump(const Duration(milliseconds: 610));
      expect(controller.playing, true);
      final gesture = await tester.startGesture(tester.getCenter(panic));
      await tester.pump(const Duration(milliseconds: 599));
      expect(controller.playing, true);
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.playing, false);
      expect(controller.padOn, false);
      await gesture.up();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
