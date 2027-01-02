import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logosworship_app/core/app_updater.dart';
import 'package:logosworship_app/core/console_controller.dart';
import 'package:logosworship_app/core/intro_timeline.dart';
import 'package:logosworship_app/core/key_detector.dart';
import 'package:logosworship_app/core/lyrics_section_engine.dart';
import 'package:logosworship_app/core/native_audio_backend.dart';
import 'package:logosworship_app/core/setlist_models.dart';
import 'package:logosworship_app/core/setlist_storage.dart';
import 'package:logosworship_app/main.dart';
import 'package:logosworship_app/ui/app_update_screen.dart';
import 'package:logosworship_app/ui/startup_update_dialog.dart';

void main() {
  group('가사 · 섹션 · 코드 자동 인식 및 이조 회귀 (QA-05~08 수정 검증)', () {
    test('한글 별칭(인/벌스/프리/후렴/브릿지/간주/태그/엔딩/마무리) 및 표기 변형 인식', () {
      const source = '''
[인]
| G | C |
벌스:
첫 번째 절 가사
[프리 코러스]
올라가는 부분
후렴
함께 찬양해
[브릿지]
새로운 고백
간주
| Em7 | C |
태그:
영원히
마무리
| G |
''';
      final sheet = LyricsSectionEngine.parse(source, totalBars: 16);
      expect(sheet.sections.map((s) => s.kind).toList(), [
        SectionKind.intro,
        SectionKind.verse,
        SectionKind.preChorus,
        SectionKind.chorus,
        SectionKind.bridge,
        SectionKind.interlude,
        SectionKind.tag,
        SectionKind.outro,
      ]);
      expect(sheet.sections[1].label, '1절');
      expect(sheet.sections[3].label, '코러스');
    });

    test('2줄 코드+가사 매칭, ChordPro, 비코드 대괄호 보존, 슬래시 코드 이조(QA-08 플랫 관례) 및 내쉬빌 표기', () {
      const source = '''
[벌스]
G      D/F#   Em7
우리 함께 노래하리라
[후렴]
[C]주님의 [G/B]사랑이 [Am7]크도다 [아멘]
''';
      final sheet = LyricsSectionEngine.parse(source, totalBars: 8);
      expect(sheet.lines, hasLength(2));
      expect(
        sheet.lines[0].chords.map((c) => (c.column, c.chord)).toList(),
        [(0, 'G'), (7, 'D/F#'), (14, 'Em7')],
      );
      expect(sheet.lines[1].text, '주님의 사랑이 크도다 [아멘]');
      expect(
        sheet.lines[1].chords.map((c) => c.chord).toList(),
        ['C', 'G/B', 'Am7'],
      );

      // QA-08 수정: flats 미지정 시 예배 악보 표준 플랫 키 관례 적용, flats: false 시 샤프 유지
      expect(LyricsSectionEngine.transposeChord('G', 1), 'Ab');
      expect(LyricsSectionEngine.transposeChord('C', 1), 'Db');
      expect(LyricsSectionEngine.transposeChord('D', 1), 'Eb');
      expect(LyricsSectionEngine.transposeChord('A', 1), 'Bb');
      expect(LyricsSectionEngine.transposeChord('F', 1), 'Gb');
      expect(LyricsSectionEngine.transposeChord('G', 1, flats: false), 'G#');
      expect(LyricsSectionEngine.transposeChord('D/F#', 1), 'Eb/G');
      expect(
        LyricsSectionEngine.transposeChord('D/F#', 1, flats: false),
        'D#/G',
      );
      expect(LyricsSectionEngine.transposeChord('D/F#', 2), 'E/G#');
      expect(LyricsSectionEngine.transposeChord('D/F#', -2), 'C/E');
      expect(LyricsSectionEngine.transposeChord('D/F#', 12), 'D/F#');
      expect(LyricsSectionEngine.transposeChord('D/F#', 0), 'D/F#');
      expect(
        LyricsSectionEngine.transposeChord('Bbmaj7/D', 2, flats: true),
        'Cmaj7/E',
      );
      expect(
        LyricsSectionEngine.transposeChord('F#m7(b5)/C#', 1, flats: false),
        'Gm7(b5)/D',
      );
      expect(LyricsSectionEngine.toNashville('D/F#', 'G'), '5/7');
      expect(LyricsSectionEngine.toNashville('G/B', 'G'), '1/3');
      expect(LyricsSectionEngine.toNashville('Am7', 'G'), '2m7');
      expect(LyricsSectionEngine.toNashville('C', 'C'), '1');
      expect(LyricsSectionEngine.toNashville('F', 'C'), '4');
      expect(LyricsSectionEngine.toNashville('G7', 'C'), '57');
    });

    test('QA-05/QA-06/QA-07 수정: 섹션 마디 비중첩·경고, 코드 진행 동기화, 프리코러스 구분, 부가 헤더·모호 단어·비정상 코드 처리', () {
      // 기본 케이스: V1 / C / V2 / C
      final basic = LyricsSectionEngine.parse(
        '하늘을 보라\n\n주의 은혜\n\n땅을 보라\n\n주의 은혜',
        totalBars: 8,
      );
      expect(basic.sections.map((s) => s.kind).toList(), [
        SectionKind.verse,
        SectionKind.chorus,
        SectionKind.verse,
        SectionKind.chorus,
      ]);

      // QA-06 수정: 반복되는 선행 문단은 preChorus, 핵심 반복 문단은 chorus로 구분
      final repeatedPre = LyricsSectionEngine.parse(
        '일절 가사\n\n프리 연결\n\n후렴 가사\n\n이절 가사\n\n프리 연결\n\n후렴 가사',
        totalBars: 12,
      );
      expect(repeatedPre.sections.map((s) => s.kind).toList(), [
        SectionKind.verse,
        SectionKind.preChorus,
        SectionKind.chorus,
        SectionKind.verse,
        SectionKind.preChorus,
        SectionKind.chorus,
      ]);

      // QA-07 수정: 부가 설명 헤더 인식, 문단 내부·끝 단독 모호 단어 보호, 비정상 코드 토큰("G,", "Am-") 거부
      final annotatedHeader = LyricsSectionEngine.parse(
        '후렴 (2회)\n찬양하세\n코러스 x2\n기뻐해\n[Chorus - 조용히]\n영광 돌려\n엔딩\nG,\nAm-\nIn\n\n엔딩',
        totalBars: 12,
      );
      expect(annotatedHeader.sections.map((s) => s.kind).toList(), [
        SectionKind.chorus,
        SectionKind.chorus,
        SectionKind.chorus,
        SectionKind.verse,
      ]);
      expect(
        annotatedHeader.lines.map((l) => l.text).toList(),
        containsAll(['엔딩', 'G,', 'Am-', 'In']),
      );
      // 문단 시작 + 본문 있음 조건에서는 단독 '엔딩'을 아웃트로 헤더로 인식
      final trailingOutro = LyricsSectionEngine.parse(
        '[후렴]\n찬양해\n\n엔딩\n| G |',
        totalBars: 8,
      );
      expect(trailingOutro.sections.last.kind, SectionKind.outro);

      // QA-05a 수정: 섹션 수 <= totalBars이면 마디 겹침 없이 최소 1마디 예약
      final exact = LyricsSectionEngine.parse(
        '[인]\n| G |\n[1절]\n가\n[프리]\n나\n[후렴]\n다\n[아웃트로]\n| G |',
        totalBars: 5,
      );
      for (var i = 1; i < exact.sections.length; i++) {
        expect(exact.sections[i].startBar, greaterThan(exact.sections[i - 1].endBar));
      }
      expect(exact.warnings, isEmpty);

      // QA-05a 수정: 섹션 수 > totalBars이면 1..totalBars 안전 범위 + 마디 부족 경고 기록
      final overflow = LyricsSectionEngine.parse(
        '[인]\n| G |\n[1절]\n가\n[프리]\n나\n[후렴]\n다\n[아웃트로]\n| G |',
        totalBars: 4,
      );
      expect(
        overflow.sections.every((s) => s.startBar >= 1 && s.endBar <= 4 && s.startBar <= s.endBar),
        true,
      );
      expect(overflow.warnings.any((w) => w.contains('마디 부족')), true);

      // QA-05b 수정: progression 별도 지정 시 sheet.chords와 line.chords 모두 동기화됨
      final overridden = LyricsSectionEngine.parse(
        '[후렴]\n[G]주님 [D/F#]찬양',
        totalBars: 4,
        progression: '| C | G | Am7 | F |',
      );
      expect(overridden.chords.map((c) => c.chord).toList(), [
        'C',
        'G',
        'Am7',
        'F',
      ]);
      expect(overridden.lines.single.chords.map((c) => c.chord).toList(), [
        'C',
        'G',
        'Am7',
        'F',
      ]);
    });

    test('키 감지: 무음/단일음 null, 동률 tied=true, 드럼 제외', () {
      expect(KeyDetector.detect(const []), isNull);
      expect(
        KeyDetector.detect(const [
          MidiNote(60, 0, 1),
          MidiNote(72, 1, 1),
          MidiNote(48, 2, 1),
        ]),
        isNull,
      );
      final chromatic = KeyDetector.detect([
        for (var i = 0; i < 12; i++) MidiNote(60 + i, i.toDouble(), 1),
      ])!;
      expect(chromatic.tied, true);
      expect(chromatic.confidence, 0);
      expect(chromatic.level, 'low');
    });
  });

  group('MR↔가이드↔AR 보컬 전환 및 곡별 기본값 (QA-09~10 수정 검증)', () {
    test('곡별 기본 보컬 레벨 복원, 스무스 페이드 중간 재요청, 단일 MR 차단, QA-09 수정', () {
      final backend = SimulatedAudioBackend(verifiedAsset: (_) => true);
      final controller = ConsoleController(backend, const [
        SetlistSong(
          id: 'mr-only',
          title: '단일 MR',
          audio: AudioPair(mrPath: 'mr.wav'),
        ),
        SetlistSong(
          id: 'pair-guide',
          title: '가이드 시작곡',
          startVocal: 0.35,
          audio: AudioPair(
            mrPath: 'mr2.wav',
            vocalPath: 'voc2.wav',
            aligned: true,
          ),
        ),
        SetlistSong(
          id: 'pair-ar',
          title: 'AR 시작곡',
          startVocal: 1.0,
          audio: AudioPair(mrPath: 'mr3.wav', arPath: 'ar3.wav', aligned: true),
        ),
      ]);
      addTearDown(controller.dispose);

      // 단일 MR 곡은 보컬 조작 차단
      expect(controller.vocalAvailable, false);
      controller.setVocal(1.0);
      expect(controller.state, CueState.blocked);

      // 두 번째 곡: 기본값 0.35 적용
      controller.moveSong(1);
      expect(controller.vocalAvailable, true);
      expect(controller.vocal, 0.35);
      expect(controller.vocalTarget, 0.35);

      // 0.35 -> 1.0 페이드 도중 0.0으로 재요청하면 현재 보간값에서 부드럽게 이어감
      controller.setVocal(1.0);
      controller.advance(const Duration(milliseconds: 850));
      final mid = controller.vocal;
      expect(mid, closeTo(0.675, 0.005));
      controller.setVocal(0.0);
      controller.advance(const Duration(milliseconds: 850));
      expect(controller.vocal, closeTo(mid / 2, 0.01));
      controller.advance(const Duration(milliseconds: 900));
      expect(controller.vocal, closeTo(0.0, 0.001));

      // QA-09 수정: Duration.zero 전달 시 즉시 반영(transitioning 미진입)
      controller.setVocal(0.62, fadeDuration: Duration.zero);
      expect(controller.vocal, closeTo(0.62, 1e-6));
      expect(controller.state, CueState.active);

      // 세 번째 곡 전환 시 곡별 기본값 1.0 적용, 패드 유지
      controller.setPad(true);
      controller.moveSong(1);
      expect(controller.vocal, 1.0);
      expect(controller.padOn, true);

      // panicStop 후 재시작 시 곡별 기본값으로 복원
      controller.panicStop();
      expect(controller.effectiveVocal, 0);
      controller.togglePlay();
      expect(controller.vocal, 1.0);
      expect(controller.effectiveVocal, 1.0);

      // QA-09 수정: 반주 뮤트 중에는 setVocal이 transitioning 상태로 진입하지 않고 목표값만 반영
      controller.muteBackingKeepPad();
      controller.setVocal(0.35);
      expect(controller.vocalTarget, 0.35);
      expect(controller.effectiveVocal, 0);
      expect(controller.state, CueState.active);
    });

    test('QA-10 수정: 미정렬 보컬 경로가 있어도 MR 검증 시 MR 단독 재생 준비 완료 + 경고 분리', () {
      const song = SetlistSong(
        id: 'unaligned-ar',
        title: '미정렬 곡',
        audio: AudioPair(mrPath: 'mr.wav', arPath: 'ar.wav', aligned: false),
      );
      final ready = OfflineReadiness.check(song, (path) => path == 'mr.wav');
      expect(ready.ready, true);
      expect(ready.issues, isEmpty);
      expect(song.audio.hasVocal, false);
      expect(
        ready.warnings,
        contains('MR과 보컬/AR 정렬 미확인 · MR 단독 재생 가능'),
      );
    });
  });

  group('6버스 수동 뮤트 우선 · Solo 잠금 · 긴급 조작 · 예비박 (QA-01~03, QA-11 수정 검증)', () {
    test('수동 뮤트 우선, 페이더×프리셋 분리, Solo 잠금, QA-03 라이브 수동 뮤트 해제 보호', () {
      final controller = ConsoleController(SimulatedAudioBackend(), const [
        SetlistSong(id: 'band', title: '밴드곡', source: SongSource.midiBand),
      ]);
      addTearDown(controller.dispose);

      controller.setChannel(ChannelBus.drums, mute: true, fader: 0.9);
      controller.setChannel(ChannelBus.piano, fader: 0.5);
      controller.setChannel(ChannelBus.keys2, fader: 0.8);
      controller.setPad(true);

      for (final preset in [
        Dynamics.full,
        Dynamics.medium,
        Dynamics.keysAndPad,
        Dynamics.padOnly,
        Dynamics.full,
      ]) {
        controller.setDynamics(preset);
        expect(controller.channelGain(ChannelBus.drums), 0);
      }

      expect(controller.channels[ChannelBus.piano]!.fader, 0.5);
      expect(controller.channelGain(ChannelBus.piano), 0.5);
      expect(controller.channelGain(ChannelBus.keys2), 0.8);

      controller.setDynamics(Dynamics.medium);
      expect(controller.channelGain(ChannelBus.keys2), closeTo(0.56, 1e-6));
      expect(controller.channelGain(ChannelBus.piano), 0.5);

      controller.setDynamics(Dynamics.keysAndPad);
      expect(controller.channelGain(ChannelBus.keys2), closeTo(0.40, 1e-6));
      expect(controller.channelGain(ChannelBus.guitar), 0);
      expect(controller.channelGain(ChannelBus.pad), 1.0);

      controller.setChannel(ChannelBus.drums, solo: true);
      expect(controller.channelGain(ChannelBus.piano), 0.5);

      controller.setChannel(ChannelBus.piano, solo: true);
      expect(controller.channelGain(ChannelBus.piano), 0.5);
      expect(controller.channelGain(ChannelBus.keys2), 0);
      expect(controller.channelGain(ChannelBus.pad), 0);

      controller.setMode(ConsoleMode.live);
      expect(controller.channels.values.every((c) => !c.solo), true);
      controller.setChannel(ChannelBus.piano, solo: true);
      expect(controller.channels[ChannelBus.piano]!.solo, false);
      expect(controller.state, CueState.blocked);

      // QA-03 수정: 라이브 모드에서 confirmLiveUnmute 없으면 컨트롤러 단에서도 뮤트 해제 거부
      controller.setChannel(ChannelBus.drums, mute: false);
      expect(controller.channels[ChannelBus.drums]!.muted, true);
      expect(controller.state, CueState.blocked);
      expect(controller.blockedReason, contains('길게 눌러'));

      // confirmLiveUnmute: true 전달 시에만 해제 허용
      controller.setChannel(
        ChannelBus.drums,
        mute: false,
        confirmLiveUnmute: true,
      );
      expect(controller.channels[ChannelBus.drums]!.muted, false);
    });

    test('QA-01/QA-02/QA-11 수정: 예비박 음수 방어, 출력 미준비 setPad 즉시 차단, moveSong(0) no-op', () {
      final backend = SimulatedAudioBackend(verifiedAsset: (_) => true);
      final controller = ConsoleController(backend, const [
        SetlistSong(
          id: 'intro-count',
          title: '예비박 곡',
          countIn: true,
          meter: Meter(4, 4),
          bpm: 60,
          totalBars: 8,
          audio: AudioPair(mrPath: 'mr.wav'),
        ),
      ]);
      addTearDown(controller.dispose);

      // QA-01 수정: 예비박(position = -3)에서도 beat == 0, pulse == 1 고정
      expect(controller.countingIn, true);
      expect(controller.position, -4);
      controller.togglePlay();
      controller.advance(const Duration(seconds: 1));
      expect(controller.countingIn, true);
      expect(controller.beat, 0);
      expect(controller.pulse, 1);

      // QA-02 수정: 출력 미준비 상태에서 setPad(true) 즉시 차단, padOn 유지 false
      backend.outputReady = false;
      controller.setPad(true);
      expect(controller.padOn, false);
      expect(controller.state, CueState.blocked);

      // QA-11 수정: moveSong(0)은 위치·재생 상태를 초기화하지 않고 no-op 처리
      backend.outputReady = true;
      controller.togglePlay(); // 이전 advance로 인해 재생 중 -> 일시정지
      controller.togglePlay(); // 다시 재생
      controller.advance(const Duration(seconds: 5));
      expect(controller.countingIn, false);
      final beforePosition = controller.position;
      controller.moveSong(0);
      expect(controller.countingIn, false);
      expect(controller.position, beforePosition);
      expect(controller.playing, true);
    });

    test('QA-04 수정: 리허설 탭 싱크(editSong) 후 유효한 loopSection·queuedSection 유지', () {
      final controller = ConsoleController(SimulatedAudioBackend(), [
        SetlistSong(
          id: 'tap-sync',
          title: '탭 싱크 곡',
          bpm: 60,
          totalBars: 8,
          sheet: LyricsSectionEngine.parse('[벌스]\n하나\n[후렴]\n둘', totalBars: 8),
        ),
      ]);
      addTearDown(controller.dispose);
      controller.cueSection(0, repeat: true);
      controller.togglePlay();
      controller.cueSection(1);
      expect(controller.loopSection, 0);
      expect(controller.queuedSection, 1);

      final updated = LyricsSectionEngine.tapSync(
        controller.song.sheet,
        1,
        5,
        0,
        moveSectionStart: true,
      );
      controller.editSong(controller.song.copyWith(sheet: updated));
      expect(controller.loopSection, 0);
      expect(controller.queuedSection, 1);

      // 섹션 수가 줄어 범위 밖이 된 경우에만 해제
      final shrunk = LyricsSectionEngine.parse('[벌스]\n하나', totalBars: 8);
      controller.editSong(controller.song.copyWith(sheet: shrunk));
      expect(controller.loopSection, 0);
      expect(controller.queuedSection, isNull);
    });
  });

  group('오프라인 JSON 셋리스트 영구 저장', () {
    test('저장·반복 덮어쓰기·복원 및 손상 JSON/비정상 스키마 폴백', () async {
      final dir = await Directory.systemTemp.createTemp('logosworship-qa-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}${Platform.pathSeparator}setlist.json');
      final repo = FileSetlistRepository(file);

      final sheet = LyricsSectionEngine.parse(
        '[벌스]\n[G]주님 찬양\n| G | D/F# |',
        totalBars: 8,
      );
      final song1 = SetlistSong(
        id: 's1',
        title: '첫 곡',
        bpm: 88,
        key: 'G',
        totalBars: 8,
        startVocal: 0.35,
        audio: const AudioPair(
          mrPath: 'songs/s1_mr.wav',
          vocalPath: 'songs/s1_voc.wav',
          aligned: true,
          offset: Duration(milliseconds: -50),
        ),
        sheet: sheet,
        intro: (startBar: 1, endBar: 2),
        loop: (startBar: 3, endBar: 6),
        countIn: true,
      );
      final controller = ConsoleController(
        SimulatedAudioBackend(),
        [song1],
        repository: repo,
      );
      addTearDown(controller.dispose);

      // 반복 변경으로 임시 파일 생성 + 원자적 덮어쓰기 검증
      controller.setChannel(ChannelBus.drums, mute: true, fader: 0.65, solo: true);
      controller.setChannel(ChannelBus.keys2, fader: 0.4);
      controller.addSong(
        const SetlistSong(
          id: 's2',
          title: '둘째 곡',
          source: SongSource.midiBand,
          midiPath: 'songs/s2.mid',
          soundFontPath: 'sf2/general.sf2',
          trackMapping: {0: ChannelBus.drums, 2: ChannelBus.piano},
        ),
      );
      controller.reorder(1, 0);
      await controller.flushStorage();

      final restored = await FileSetlistRepository(file).load();
      expect(restored, isNotNull);
      expect(restored!.songs.map((s) => s.id).toList(), ['s2', 's1']);
      expect(restored.songs.first.trackMapping, {
        0: ChannelBus.drums,
        2: ChannelBus.piano,
      });
      final saved1 = restored.songs.last;
      expect(saved1.startVocal, 0.35);
      expect(saved1.audio.offset, const Duration(milliseconds: -50));
      expect(saved1.countIn, true);
      expect(saved1.intro, (startBar: 1, endBar: 2));
      expect(saved1.loop, (startBar: 3, endBar: 6));
      expect(saved1.sheet.barChart, isNotEmpty);
      expect(restored.channels[ChannelBus.drums]!.muted, true);
      expect(restored.channels[ChannelBus.drums]!.fader, closeTo(0.65, 1e-6));
      expect(restored.channels[ChannelBus.drums]!.solo, false);
      expect(restored.channels[ChannelBus.keys2]!.fader, closeTo(0.4, 1e-6));

      // 임시 디렉터리 잔여 없음 확인
      expect(
        dir.listSync().whereType<Directory>().where((d) => d.path.contains('.setlist-')),
        isEmpty,
      );

      // 손상 파일 / 잘못된 버전 / 빈 곡 목록 / 잘못된 JSON 타입 폴백
      for (final bad in [
        '{broken-json',
        '[]',
        '{"version":2,"songs":[],"channels":{}}',
        '{"version":1,"songs":[],"channels":{}}',
      ]) {
        await file.writeAsString(bad);
        expect(await FileSetlistRepository(file).load(), isNull);
      }

      // 파일 미존재 폴백
      final missing = File('${dir.path}${Platform.pathSeparator}missing.json');
      expect(await FileSetlistRepository(missing).load(), isNull);
    });
  });

  group('UI 회귀: 긴급 조작 2단계 · 바텀시트 믹서 인라인 경고 · UX 신규 기능 · 태블릿 셋리스트(QA-12)', () {
    testWidgets('폰(390×844) 바텀시트 믹서 인라인 경고, 전체 정지 드래그 취소, 예비박 가사 예고', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = ConsoleController(SimulatedAudioBackend(), [
        SetlistSong(
          id: 'band',
          title: '밴드 UI 테스트',
          source: SongSource.midiBand,
          countIn: true,
          sheet: LyricsSectionEngine.parse('[벌스]\n[G]첫 가사', totalBars: 8),
        ),
      ]);
      addTearDown(controller.dispose);
      controller.setChannel(ChannelBus.drums, mute: true);

      await tester.pumpWidget(LogosWorshipApp(controller: controller));
      await tester.tap(find.text('라이브 모드'));
      await tester.pumpAndSettle();

      // QA-01 UI: 예비박 중에는 '예비박'과 '첫 줄 대기'만 표시
      expect(find.text('예비박'), findsOneWidget);
      expect(find.text('첫 줄 대기'), findsOneWidget);

      // 재생 + 패드 ON 상태에서 0.6초 유지 중 18px 초과 드래그 시 전체 정지 취소됨
      await tester.tap(find.text('재생'));
      await tester.pump();
      await tester.tap(find.text('패드 꺼짐').hitTestable());
      await tester.pump();
      final panic = find.byKey(const Key('panic-hold'));
      final drag = await tester.startGesture(tester.getCenter(panic));
      await tester.pump(const Duration(milliseconds: 300));
      await drag.moveBy(const Offset(30, 0));
      await tester.pump(const Duration(milliseconds: 400));
      await drag.up();
      expect(controller.playing, true);
      expect(controller.padOn, true);

      // 바텀시트 6채널 믹서: Solo 없음, drums 수동 뮤트 1탭 시 시트 내부 인라인 경고 노출
      await tester.tap(find.text('6채널 믹서').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Solo'), findsNothing);
      expect(find.text('수동 뮤트'), findsOneWidget);
      final drumsMute = find.byTooltip('drums 뮤트');
      await tester.tap(drumsMute);
      await tester.pump();
      expect(controller.channels[ChannelBus.drums]!.muted, true);
      expect(find.byKey(const Key('mixer-unmute-warning')), findsOneWidget);

      // 길게 누르면 수동 뮤트 해제됨
      await tester.longPress(drumsMute);
      await tester.pump();
      expect(controller.channels[ChannelBus.drums]!.muted, false);
      expect(find.byKey(const Key('mixer-unmute-warning')), findsNothing);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('QA-12 수정: 태블릿 가로 셋리스트 탭 전환, 3단 코드/내쉬빌/숨김 토글, 키업 예고', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 700);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = ConsoleController(SimulatedAudioBackend(), [
        const SetlistSong(id: 's1', title: '첫 번째 곡'),
        SetlistSong(
          id: 's2',
          title: '두 번째 곡',
          key: 'G',
          totalBars: 8,
          sheet: LyricsSectionEngine.parse(
            '[벌스]\n[G]현재 가사\n[후렴]\n[D/F#]다음 가사',
            totalBars: 8,
          ),
        ),
      ]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(LogosWorshipApp(controller: controller));
      await tester.tap(find.text('라이브 모드'));
      await tester.pumpAndSettle();

      // QA-12 수정: 태블릿 가로 좌측 셋리스트 직접 탭으로 곡 전환
      await tester.tap(find.widgetWithText(ListTile, '두 번째 곡'));
      await tester.pump();
      expect(controller.index, 1);
      expect(controller.song.id, 's2');

      // 재생 중 키업(+1) 예약 시 다음 줄에 주황색(0xfffb923c) ↑+1 예고 배지 표시
      controller.togglePlay();
      controller.changeKey(1);
      await tester.pump();
      final badge = find.text('↑+1');
      expect(badge, findsOneWidget);
      final badgeWidget = tester.widget<Text>(badge);
      expect(badgeWidget.style?.color, const Color(0xfffb923c));

      // 3단 토글: 코드명 -> 1-4-5 -> 숨김 -> 코드명
      await tester.tap(find.text('코드명'));
      await tester.pump();
      expect(find.text('1-4-5'), findsOneWidget);
      // 다음 가사(D/F#, 키 +1 => Ab 기준 5/7)
      expect(find.textContaining('5/7'), findsOneWidget);
      await tester.tap(find.text('1-4-5'));
      await tester.pump();
      expect(find.text('숨김'), findsOneWidget);
      expect(find.text('↑+1'), findsNothing);
      await tester.tap(find.text('숨김'));
      await tester.pump();
      expect(find.text('코드명'), findsOneWidget);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('리허설 미니 코드 키패드 조합 입력, TAP SYNC 64dp·되돌리기·±1박 보정, 코드표 보존', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final sheet = LyricsSectionEngine.parse(
        '[벌스]\n[G]첫 줄\n| G | D |\n[후렴]\n둘째 줄',
        totalBars: 8,
      );
      final controller = ConsoleController(SimulatedAudioBackend(), [
        SetlistSong(
          id: 'ux',
          title: '키패드 테스트',
          bpm: 120,
          totalBars: 8,
          sheet: LyricsSectionEngine.tapSync(sheet, 0, 8, 0),
        ),
      ]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(LogosWorshipApp(controller: controller));

      // 추가 결함 수정: 가사+코드표 공존 보존 및 섹션 밖으로 이동한 줄 유지
      final lyricsField = tester.widget<TextField>(
        find.byType(TextField).first,
      );
      expect(lyricsField.controller!.text, contains('| G | D |'));
      expect(lyricsField.controller!.text.split('[코러스]').first, contains('첫 줄'));

      // 미니 코드 키패드: D + sus4 + /F# -> 'Dsus4/F#' 삽입
      await tester.tap(find.widgetWithText(ChoiceChip, 'D'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilterChip, 'sus4'));
      await tester.pump();
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('/F#').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('코드 넣기'));
      await tester.pump();
      final progField = tester
          .widgetList<TextField>(find.byType(TextField))
          .firstWhere((f) => f.decoration?.labelText == '코드 진행 편집');
      expect(progField.controller!.text, 'Dsus4/F#');

      // TAP SYNC 버튼 높이 64dp 확인 및 되돌리기 / ±1박 보정
      final tapSyncFinder = find.widgetWithText(FilledButton, 'TAP SYNC (1줄)');
      expect(tester.getSize(tapSyncFinder).height, greaterThanOrEqualTo(64));
      controller.togglePlay();
      await tester.pump();
      await tester.tap(tapSyncFinder);
      await tester.pump();
      expect(find.widgetWithText(FilledButton, 'TAP SYNC (2줄)'), findsOneWidget);
      final afterSync = controller.song.sheet.lines.first;
      await tester.tap(find.text('+1박'));
      await tester.pump();
      final afterPlus = controller.song.sheet.lines.first;
      expect(
        afterPlus.bar > afterSync.bar || afterPlus.beat > afterSync.beat,
        true,
      );
      await tester.tap(find.text('이전 줄 되돌리기'));
      await tester.pump();
      expect(controller.song.sheet.lines.first.bar, afterSync.bar);
      expect(controller.song.sheet.lines.first.beat, afterSync.beat);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('플랫폼 설정 검증', () {
    test('iOS Info.plist 백그라운드 오디오 및 전 플랫폼 LogosWorship 표시 이름', () {
      final infoPlist = File(
        'ios/Runner/Info.plist',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      expect(
        infoPlist,
        contains('<key>CFBundleDisplayName</key>\n\t<string>LogosWorship</string>'),
      );
      expect(infoPlist, contains('<key>UIBackgroundModes</key>'));
      expect(infoPlist, contains('<string>audio</string>'));

      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(manifest, contains('android:label="LogosWorship"'));

      final windowsMain = File('windows/runner/main.cpp').readAsStringSync();
      expect(windowsMain, contains('L"LogosWorship"'));
    });
  });

  group('실 DLL FFI 경계 케이스 및 ConsoleController 연동', () {
    const rate = 8000;
    const dll = 'native/audio_engine/build/worship_audio_engine.dll';

    void writeWav(File file, int Function(int) sample, {int seconds = 3}) {
      final count = rate * seconds;
      final bytes = ByteData(44 + count * 2)
        ..setUint32(0, 0x52494646)
        ..setUint32(4, 36 + count * 2, Endian.little)
        ..setUint32(8, 0x57415645)
        ..setUint32(12, 0x666d7420)
        ..setUint32(16, 16, Endian.little)
        ..setUint16(20, 1, Endian.little)
        ..setUint16(22, 1, Endian.little)
        ..setUint32(24, rate, Endian.little)
        ..setUint32(28, rate * 2, Endian.little)
        ..setUint16(32, 2, Endian.little)
        ..setUint16(34, 16, Endian.little)
        ..setUint32(36, 0x64617461)
        ..setUint32(40, count * 2, Endian.little);
      for (var i = 0; i < count; i++) {
        bytes.setInt16(44 + i * 2, sample(i), Endian.little);
      }
      file.writeAsBytesSync(bytes.buffer.asUint8List());
    }

    NativeFfiAudioBackend openDll({double smoothing = 0.02}) {
      final backend = NativeFfiAudioBackend.tryOpen(
        sampleRate: rate,
        libraryPath: File(dll).absolute.path,
        sliderSmoothingSeconds: smoothing,
      );
      expect(backend, isNotNull);
      addTearDown(backend!.dispose);
      return backend;
    }

    test('미존재/손상 다음 WAV 스테이징 실패 시 기존 곡·패드·재생 보존 및 AR-only 차단', () {
      final dir = Directory.systemTemp.createTempSync('logosworship-qa-ffi-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final mr = File('${dir.path}/mr.wav');
      final vocal = File('${dir.path}/vocal.wav');
      final corrupt = File('${dir.path}/corrupt.wav')
        ..writeAsBytesSync([0x52, 0x49, 0x46, 0x46]);
      final missing = File('${dir.path}/missing.wav');
      writeWav(mr, (f) => (f % 29 - 14) * 350);
      writeWav(vocal, (_) => 4000);

      final backend = openDll();
      final arOnly = SetlistSong(
        id: 'ar-only',
        title: '완성 AR만 있음',
        audio: AudioPair(mrPath: mr.path, arPath: vocal.path, aligned: true),
      );
      expect(backend.readiness(arOnly).ready, false);
      expect(
        backend.readiness(arOnly).issues.single,
        contains('분리 보컬 WAV'),
      );

      final controller = ConsoleController(backend, [
        SetlistSong(
          id: 'valid',
          title: '정상 곡',
          key: 'G',
          audio: AudioPair(mrPath: mr.path, vocalPath: vocal.path, aligned: true),
        ),
        SetlistSong(
          id: 'bad-corrupt',
          title: '손상 곡',
          audio: AudioPair(mrPath: corrupt.path),
        ),
        SetlistSong(
          id: 'bad-missing',
          title: '미존재 곡',
          audio: AudioPair(mrPath: missing.path),
        ),
      ]);
      addTearDown(controller.dispose);

      controller.setMode(ConsoleMode.live);
      controller.setPad(true);
      controller.togglePlay();
      backend.renderInterleaved(256);

      controller.moveSong(1);
      expect(controller.song.id, 'valid');
      expect(controller.state, CueState.blocked);
      expect(controller.playing, true);
      expect(controller.padOn, true);
      expect(backend.readState().playing, true);
      expect(backend.readState().padOn, true);

      controller.moveSong(2);
      expect(controller.song.id, 'valid');
      expect(controller.state, CueState.blocked);
      expect(backend.renderInterleaved(128).any((v) => v != 0), true);
    }, skip: !Platform.isWindows);

    test('재생 전 패드 ON → panicStop 첫 프레임 0.0f, 라우트 손실 잠금, 보컬 슬라이더 vs 1.7초 페이드', () {
      final dir = Directory.systemTemp.createTempSync('logosworship-qa-ffi2-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final mr = File('${dir.path}/mr.wav');
      final vocal = File('${dir.path}/vocal.wav');
      writeWav(mr, (_) => 2000, seconds: 5);
      writeWav(vocal, (_) => 8000, seconds: 5);

      final backend = openDll(smoothing: 0.02);
      final controller = ConsoleController(backend, [
        SetlistSong(
          id: 's1',
          title: '보컬/안전 곡',
          key: 'D',
          audio: AudioPair(mrPath: mr.path, vocalPath: vocal.path, aligned: true),
        ),
      ]);
      addTearDown(controller.dispose);

      // 재생 전 단독 패드 ON
      controller.setPad(true);
      expect(backend.renderInterleaved(256).any((v) => v != 0), true);
      expect(backend.readState().playing, false);
      expect(backend.readState().padOn, true);

      // panicStop 직후 첫 프레임부터 정확한 0.0f
      controller.panicStop();
      final afterPanic = backend.renderInterleaved(64);
      expect(afterPanic.every((v) => v == 0.0), true);
      expect(backend.readState().padOn, false);

      // 보컬 1.7초 페이드 vs 슬라이더 20ms 스무딩
      controller.togglePlay();
      backend.renderInterleaved(1);
      controller.setVocal(1.0); // 기본 1.7초 페이드
      backend.renderInterleaved(6800); // 0.85s @ 8kHz
      expect(backend.readState().vocalGain, closeTo(0.5, 0.01));
      backend.renderInterleaved(6800);
      expect(backend.readState().vocalGain, closeTo(1.0, 0.001));

      controller.setVocal(0.2, fadeDuration: Duration.zero); // 슬라이더 20ms
      backend.renderInterleaved(80); // 10ms
      expect(backend.readState().vocalGain, closeTo(0.6, 0.01));
      backend.renderInterleaved(80); // 20ms 완료
      expect(backend.readState().vocalGain, closeTo(0.2, 0.001));

      // 라우트 손실 → 확인 후에도 명시적 재생 전까지 무음
      backend.simulateRouteLost();
      expect(backend.outputReady, false);
      expect(backend.renderInterleaved(64).every((v) => v == 0.0), true);
      expect(backend.confirmRoute(), true);
      expect(backend.renderInterleaved(64).every((v) => v == 0.0), true);
      backend.play();
      expect(backend.renderInterleaved(128).any((v) => v != 0), true);
    }, skip: !Platform.isWindows);

    test('onMemoryPressure() 은퇴 스트림 회수 및 안전한 이중 dispose()', () {
      final dir = Directory.systemTemp.createTempSync('logosworship-qa-ffi3-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final mr1 = File('${dir.path}/mr1.wav');
      final mr2 = File('${dir.path}/mr2.wav');
      writeWav(mr1, (_) => 1000);
      writeWav(mr2, (_) => 2000);

      final backend = openDll();
      final controller = ConsoleController(backend, [
        SetlistSong(id: 'a', title: 'A', audio: AudioPair(mrPath: mr1.path)),
        SetlistSong(id: 'b', title: 'B', audio: AudioPair(mrPath: mr2.path)),
      ]);
      controller.setMode(ConsoleMode.live);
      controller.togglePlay();
      backend.renderInterleaved(128);
      controller.moveSong(1);
      backend.renderInterleaved(128);

      controller.handleMemoryPressure();
      expect(backend.reclaimRetired(), 0);

      controller.dispose();
      backend.dispose(); // 이중 dispose 안전
      expect(backend.outputReady, false);
      expect(() => backend.readState(), throwsStateError);
    }, skip: !Platform.isWindows);
  });

  group('저메모리 UI 국소 갱신 및 메모리 압박 캐시 정리', () {
    testWidgets('섹션 내 40ms advance()는 Scaffold를 리빌드하지 않고 가사/진행바만 갱신한다', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final backend = _PressureSpyBackend();
      final controller = ConsoleController(backend, [
        SetlistSong(
          id: 'perf',
          title: '국소 갱신 테스트',
          bpm: 60,
          totalBars: 8,
          audio: const AudioPair(
            mrPath: 'mr.wav',
            vocalPath: 'voc.wav',
            aligned: true,
          ),
          sheet: LyricsSectionEngine.parse(
            '[벌스]\n첫 번째 줄\n둘째 줄\n[후렴]\n후렴 가사',
            totalBars: 8,
          ),
        ),
      ]);
      addTearDown(controller.dispose);

      var structuralNotifies = 0;
      var tickUpdates = 0;
      final sub = controller.changes.listen((_) => structuralNotifies++);
      void onTick() => tickUpdates++;
      controller.playbackTick.addListener(onTick);
      addTearDown(() {
        sub.cancel();
        controller.playbackTick.removeListener(onTick);
      });

      await tester.pumpWidget(LogosWorshipApp(controller: controller));
      await tester.tap(find.text('라이브 모드'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('재생'));
      await tester.pump();

      final scaffoldBefore = tester.widget<Scaffold>(find.byType(Scaffold));
      structuralNotifies = 0;
      tickUpdates = 0;

      // 같은 섹션(벌스 1~4마디) 내 40ms 틱 반복
      for (var i = 0; i < 10; i++) {
        controller.advance(const Duration(milliseconds: 40));
        await tester.pump();
      }
      final scaffoldAfter = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(identical(scaffoldBefore, scaffoldAfter), true);
      expect(structuralNotifies, 0);
      expect(tickUpdates, 10);
      expect(controller.playbackTick.value.position, closeTo(0.4, 1e-4));

      // 메모리 압박 이벤트 시 backend.onMemoryPressure() 호출 및 정상 재렌더 유지
      tester.binding.handleMemoryPressure();
      await tester.pump();
      expect(backend.memoryPressureCalls, 1);
      final progressBefore = tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value!;
      controller.advance(const Duration(milliseconds: 40));
      await tester.pump();
      final progressAfter = tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value!;
      expect(progressAfter, greaterThan(progressBefore));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('로고스온 방식 인앱 업데이트 독립 회귀', () {
    const validSha =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    const apkBytes = [0x50, 0x4b, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00];

    String manifestJson({
      required String name,
      required int code,
      String url = 'https://example.com/LogosWorship.apk',
      String sha = validSha,
      List<String> notes = const ['최신 변경'],
      List<Map<String, Object>>? changelog,
    }) => jsonEncode({
      'versionName': name,
      'versionCode': code,
      'driveFileId': '',
      'downloadUrl': url,
      'sha256': sha,
      'notes': notes,
      'changelog':
          changelog ??
          [
            {'version': name, 'changes': notes},
          ],
    });

    test('이중 URL 병렬 최상위 versionCode 선택·동률 우선·단일 실패 폴백', () async {
      final primaryC = Completer<UpdateHttpResponse>();
      final fallbackC = Completer<UpdateHttpResponse>();
      final requested = <String>[];
      final updater = AppUpdater(
        client: _QaHttpClient((uri) {
          requested.add(uri.toString());
          return uri.toString() == kUpdateManifestUrl
              ? primaryC.future
              : fallbackC.future;
        }),
      );

      final pending = updater.fetchLatestManifest();
      expect(requested, [kUpdateManifestUrl, kUpdateManifestFallbackUrl]);
      primaryC.complete(
        UpdateHttpResponse(
          200,
          Stream.value(
            utf8.encode(
              manifestJson(name: '1.1.0', code: 2, notes: ['기본 URL']),
            ),
          ),
        ),
      );
      fallbackC.complete(
        UpdateHttpResponse(
          200,
          Stream.value(
            utf8.encode(
              manifestJson(name: '1.3.0', code: 5, notes: ['폴백 최신']),
            ),
          ),
        ),
      );
      final best = (await pending)!;
      expect(best.versionCode, 5);
      expect(best.versionName, '1.3.0');
      expect(best.notes, ['폴백 최신']);

      // 동률일 때는 기본 URL 우선
      final tied = AppUpdater(
        client: _QaHttpClient(
          (uri) => UpdateHttpResponse(
            200,
            Stream.value(
              utf8.encode(
                manifestJson(
                  name: '1.3.0',
                  code: 5,
                  notes: [
                    uri.toString() == kUpdateManifestUrl ? '기본 우선' : '폴백',
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect((await tied.fetchLatestManifest())!.notes, ['기본 우선']);

      // 기본 URL 오류 시 폴백 응답 채택
      final fallbackOnly = AppUpdater(
        client: _QaHttpClient(
          (uri) => uri.toString() == kUpdateManifestUrl
              ? const UpdateHttpResponse(503, Stream.empty())
              : UpdateHttpResponse(
                  200,
                  Stream.value(
                    utf8.encode(manifestJson(name: '1.2.0', code: 3)),
                  ),
                ),
        ),
      );
      expect((await fallbackOnly.fetchLatestManifest())!.versionCode, 3);
    });

    test('누적 changesSince / olderChanges / versionsBehind 정렬 정확성', () {
      final manifest = UpdateManifest.parse(
        manifestJson(
          name: '1.3.0',
          code: 5,
          changelog: [
            {
              'version': '1.1.0',
              'changes': ['MIDI 파서 추가'],
            },
            {
              'version': '1.3.0',
              'changes': ['6버스 신스 연동'],
            },
            {
              'version': '1.0.0',
              'changes': ['초기 릴리스'],
            },
            {
              'version': '1.2.0',
              'changes': ['인앱 업데이트'],
            },
          ],
        ),
      )!;
      expect(
        manifest.changesSince('1.1.0').map((e) => e.version).toList(),
        ['1.3.0', '1.2.0'],
      );
      expect(
        manifest.olderChanges('1.1.0').map((e) => e.version).toList(),
        ['1.1.0', '1.0.0'],
      );
      expect(
        manifest.versionsBehind(
          currentVersionCode: 2,
          currentVersionName: '1.1.0',
        ),
        2,
      );
      expect(
        manifest.versionsBehind(
          currentVersionCode: 5,
          currentVersionName: '1.3.0',
        ),
        0,
      );
      expect(manifest.changesSince('1.3.0'), isEmpty);
      expect(manifest.changesSince('1.4.0'), isEmpty);
    });

    test('HTML 페이지 거부(헤더/매직바이트) 및 SHA-256 불일치 자동 삭제', () async {
      final dir = await Directory.systemTemp.createTemp('logosworship-qa-upd-');
      addTearDown(() => dir.delete(recursive: true));
      final native = _QaUpdaterNative(dir)..hash = validSha;
      final manifest = UpdateManifest.parse(
        manifestJson(name: '1.2.0', code: 2),
      )!;

      // 1) Content-Type text/html 거부
      final htmlHeader = AppUpdater(
        native: native,
        client: _QaHttpClient(
          (_) => UpdateHttpResponse(
            200,
            Stream.value(apkBytes),
            contentType: 'text/html; charset=utf-8',
            contentLength: apkBytes.length,
          ),
        ),
      );
      final r1 = await htmlHeader.download(manifest);
      expect(r1.ok, false);
      expect(r1.status, 'failed');

      // 2) Content-Type이 옥텟스트림이어도 HTML 본문(매직 바이트 불일치) 거부
      final htmlBody = AppUpdater(
        native: native,
        client: _QaHttpClient(
          (_) => UpdateHttpResponse(
            200,
            Stream.value(utf8.encode('<!DOCTYPE html><html>login</html>')),
            contentType: 'application/octet-stream',
          ),
        ),
      );
      final r2 = await htmlBody.download(manifest);
      expect(r2.ok, false);
      expect(r2.status, 'failed');

      // 3) SHA-256 불일치 시 자동 삭제
      native.hash = 'f' * 64;
      final badHash = AppUpdater(
        native: native,
        client: _QaHttpClient(
          (_) => UpdateHttpResponse(
            200,
            Stream.value(apkBytes),
            contentLength: apkBytes.length,
          ),
        ),
      );
      final r3 = await badHash.download(manifest);
      expect(r3.status, 'mismatch');
      expect(r3.path, isNull);
      final updatesDir = Directory('${dir.path}/updates');
      expect(
        updatesDir.existsSync() ? updatesDir.listSync() : const [],
        isEmpty,
      );
    });

    testWidgets('시작 팝업은 라이브·재생·패드 ON 및 비동기 전환 중에도 억제된다', (tester) async {
      final controller = ConsoleController(SimulatedAudioBackend(), const [
        SetlistSong(id: 's1', title: '예배 곡'),
      ]);
      addTearDown(controller.dispose);
      final manifest = UpdateManifest.parse(
        manifestJson(name: '1.2.0', code: 2, notes: ['개선 사항']),
      )!;
      final native = _QaUpdaterNative(null);
      final settings = UpdateCheckSettings(InMemoryUpdateSettingsRepository());
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              ctx = context;
              return const Scaffold();
            },
          ),
        ),
      );

      final immediateUpdater = _QaStaticUpdater(
        native: native,
        manifest: manifest,
      );
      Future<void> trigger(AppUpdater u) => maybeShowStartupUpdatePrompt(
        ctx,
        controller: controller,
        updater: u,
        settings: settings,
        forceInTest: true,
      );

      controller.setMode(ConsoleMode.live);
      await trigger(immediateUpdater);
      controller.setMode(ConsoleMode.rehearsal);
      controller.togglePlay();
      await trigger(immediateUpdater);
      controller.togglePlay();
      controller.setPad(true);
      await trigger(immediateUpdater);
      await tester.pump();
      expect(find.text('새 업데이트가 있어요'), findsNothing);

      // 매니페스트 조회 중 라이브로 전환되면 완료 후에도 팝업을 띄우지 않는다
      controller.setPad(false);
      final deferred = Completer<UpdateManifest?>();
      final pending = trigger(
        _QaDeferredUpdater(native: native, future: deferred.future),
      );
      controller.setMode(ConsoleMode.live);
      deferred.complete(manifest);
      await pending;
      await tester.pump();
      expect(find.text('새 업데이트가 있어요'), findsNothing);
    });

    test('다운로드 취소·설치 권한 안내·파일 설정 영속화(실제 파일 I/O)', () async {
      final dir = await Directory.systemTemp.createTemp('logosworship-qa-io-');
      addTearDown(() => dir.delete(recursive: true));
      final repo = FileUpdateSettingsRepository(
        File('${dir.path}/update-settings.json'),
      );
      final settings = UpdateCheckSettings(repo);
      await settings.load();
      expect(settings.autoCheckOnStart.value, true);
      await settings.setAutoCheckOnStart(false);
      expect(await repo.load(), false);
      await settings.setAutoCheckOnStart(true);
      expect(await repo.load(), true);

      final native = _QaUpdaterNative(dir)
        ..hash = validSha
        ..permitted = false;
      final manifest = UpdateManifest.parse(
        manifestJson(name: '1.2.0', code: 2, notes: ['신규 기능']),
      )!;
      final chunkController = StreamController<List<int>>();
      final updater = _QaStaticUpdater(
        native: native,
        manifest: manifest,
        client: _QaHttpClient(
          (_) => UpdateHttpResponse(
            200,
            chunkController.stream,
            contentLength: apkBytes.length,
          ),
        ),
      );
      var cancel = false;
      final dlFuture = updater.download(
        manifest,
        isCancelled: () => cancel,
        onProgress: (_, _) => cancel = true,
      );
      chunkController.add(apkBytes.take(4).toList());
      chunkController.add(apkBytes.skip(4).toList());
      await chunkController.close();
      expect((await dlFuture).status, 'cancelled');
      final updatesDir = Directory('${dir.path}/updates');
      expect(
        updatesDir.existsSync() ? updatesDir.listSync() : const [],
        isEmpty,
      );
      expect(
        await updater.install('dummy.apk'),
        UpdateInstallResult.needsPermission,
      );
    });

    testWidgets('업데이트 화면 다운로드 진행·취소·설치 권한 안내·자동 확인 토글 UI', (tester) async {
      final repo = InMemoryUpdateSettingsRepository();
      final settings = UpdateCheckSettings(repo);
      final native = _QaUpdaterNative(null)
        ..hash = validSha
        ..permitted = false;
      final manifest = UpdateManifest.parse(
        manifestJson(name: '1.2.0', code: 2, notes: ['신규 기능']),
      )!;
      final updater = _QaControllableUpdater(
        native: native,
        manifest: manifest,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: AppUpdateScreen(updater: updater, settings: settings),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 다운로드 진행 중 취소 버튼 노출 → 취소 시 문구 표시
      final firstDl = Completer<DownloadOutcome>();
      updater.nextDownload = firstDl;
      await tester.tap(find.text('업데이트'));
      await tester.pump();
      expect(find.text('취소'), findsOneWidget);
      updater.lastProgress?.call(3, 6);
      await tester.pump();
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        closeTo(0.5, 1e-6),
      );
      await tester.tap(find.text('취소'));
      await tester.pump();
      expect(updater.lastCancelled?.call(), true);
      firstDl.complete(const DownloadOutcome('cancelled'));
      await tester.pumpAndSettle();
      expect(find.text('다운로드를 취소했어요.'), findsOneWidget);

      // 2) 다운로드 완료 후 설치 권한 미허용 시 안내 및 설정 화면 요청
      final secondDl = Completer<DownloadOutcome>();
      updater.nextDownload = secondDl;
      await tester.tap(find.text('업데이트'));
      await tester.pump();
      secondDl.complete(
        const DownloadOutcome('ok', path: '/cache/updates/app.apk'),
      );
      await tester.pumpAndSettle();
      expect(find.text('이 앱의 설치 권한을 허용한 뒤 다시 설치하세요.'), findsOneWidget);
      expect(native.permissionSettingsOpened, 1);

      // 3) 자동 확인 토글 반영
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(repo.enabled, false);
      expect(settings.autoCheckOnStart.value, false);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('실 DLL 2순위 어플 밴드 & WAVE_FORMAT_EXTENSIBLE 독립 회귀', () {
    const rate = 8000;
    const dll = 'native/audio_engine/build/worship_audio_engine.dll';

    void writeExtWav(
      File file, {
      required int subFormat,
      int bits = 16,
      int validBits = 16,
      int fmtSize = 40,
      bool badGuidTail = false,
      int frames = rate,
    }) {
      final bytesPerSample = bits ~/ 8;
      final dataSize = frames * bytesPerSample;
      final dataOffset = 12 + 8 + fmtSize + 8;
      final bytes = ByteData(dataOffset + dataSize)
        ..setUint32(0, 0x52494646)
        ..setUint32(4, dataOffset - 8 + dataSize, Endian.little)
        ..setUint32(8, 0x57415645)
        ..setUint32(12, 0x666d7420)
        ..setUint32(16, fmtSize, Endian.little)
        ..setUint16(20, 0xfffe, Endian.little)
        ..setUint16(22, 1, Endian.little)
        ..setUint32(24, rate, Endian.little)
        ..setUint32(28, rate * bytesPerSample, Endian.little)
        ..setUint16(32, bytesPerSample, Endian.little)
        ..setUint16(34, bits, Endian.little);
      if (fmtSize >= 40) {
        bytes
          ..setUint16(36, 22, Endian.little)
          ..setUint16(38, validBits, Endian.little)
          ..setUint32(40, 4, Endian.little)
          ..setUint16(44, subFormat, Endian.little);
        bytes.buffer.asUint8List().setAll(46, [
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
          badGuidTail ? 99 : 113,
        ]);
      }
      bytes
        ..setUint32(dataOffset - 8, 0x64617461)
        ..setUint32(dataOffset - 4, dataSize, Endian.little);
      for (var i = 0; i < frames; i++) {
        if (subFormat == 3 && bits == 32) {
          bytes.setFloat32(dataOffset + i * 4, 0.25, Endian.little);
        } else if (bits == 16) {
          bytes.setInt16(dataOffset + i * 2, 4000, Endian.little);
        }
      }
      file.writeAsBytesSync(bytes.buffer.asUint8List());
    }

    void writeBandMidi(File file) {
      List<int> u16(int v) => [v >> 8, v & 255];
      List<int> u32(int v) => [...u16(v >> 16), ...u16(v & 65535)];
      List<int> trk(int ch, int prog, int key, String name) {
        final nameBytes = utf8.encode(name);
        return [
          0, 0xff, 0x03, nameBytes.length, ...nameBytes,
          0, 0xc0 + ch, prog,
          0, 0x90 + ch, key, 96,
          0x8f, 0, 0x80 + ch, key, 0,
          0, 0xff, 0x2f, 0,
        ];
      }

      final tracks = [
        [0, 0xff, 0x51, 3, 7, 161, 32, 0, 0xff, 0x2f, 0],
        trk(9, 0, 36, '드럼'),
        trk(1, 33, 40, '베이스'),
        trk(2, 25, 52, '기타'),
        trk(0, 0, 60, '피아노'),
        trk(3, 12, 64, 'Keys2-8-15'),
        trk(4, 65, 67, 'Keys2-56-79'),
        trk(5, 99, 71, 'Keys2-80-127'),
        trk(6, 89, 55, '패드'),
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
        for (final t in tracks) ...[0x4d, 0x54, 0x72, 0x6b, ...u32(t.length), ...t],
      ]);
    }

    NativeFfiAudioBackend openDll() {
      final b = NativeFfiAudioBackend.tryOpen(
        sampleRate: rate,
        libraryPath: File(dll).absolute.path,
      );
      expect(b, isNotNull);
      addTearDown(b!.dispose);
      return b;
    }

    test('지연 로딩: 음원 전용 셋리스트는 밴드 미할당, 밴드 전환·해제 및 패드 유지', () {
      final dir = Directory.systemTemp.createTempSync('logosworship-qa-band1-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final wav = File('${dir.path}/mr.wav');
      final mid = File('${dir.path}/band.mid');
      writeExtWav(wav, subFormat: 1);
      writeBandMidi(mid);

      final audioBackend = openDll();
      final audioSong = SetlistSong(
        id: 'aud',
        title: '음원곡',
        audio: AudioPair(mrPath: wav.path),
      );
      final bandSong = SetlistSong(
        id: 'bnd',
        title: '밴드곡',
        source: SongSource.midiBand,
        midiPath: mid.path,
      );

      final audioOnly = ConsoleController(audioBackend, [audioSong]);
      addTearDown(audioOnly.dispose);
      expect(audioBackend.hasBand, false);
      audioOnly.togglePlay();
      expect(audioBackend.renderInterleaved(128).any((v) => v != 0), true);
      expect(audioBackend.hasBand, false);

      final mixedBackend = openDll();
      final mixed = ConsoleController(mixedBackend, [audioSong, bandSong]);
      addTearDown(mixed.dispose);
      expect(mixedBackend.hasBand, false);
      mixed.setPad(true);
      mixed.moveSong(1);
      expect(mixedBackend.hasBand, true);
      expect(mixedBackend.readState().padOn, true);
      mixed.moveSong(-1);
      expect(mixedBackend.hasBand, false);
      expect(mixedBackend.readState().padOn, true);
    }, skip: !Platform.isWindows);

    test('실 DLL 6버스 폴백 분류·수동 뮤트 우선·드럼 비이조·panicStop 첫 프레임 0.0f', () {
      final dir = Directory.systemTemp.createTempSync('logosworship-qa-band2-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final mid = File('${dir.path}/band.mid');
      writeBandMidi(mid);
      final bandSong = SetlistSong(
        id: 'b',
        title: '밴드 검증',
        source: SongSource.midiBand,
        midiPath: mid.path,
      );

      // 1) GM 폴백(8-15, 56-79, 80-127) 검증
      final probe = openDll();
      probe.selectSong(bandSong, keepPad: false, vocalLevel: 0);
      expect(probe.bandBusForTrack(1), ChannelBus.drums);
      expect(probe.bandBusForTrack(2), ChannelBus.bass);
      expect(probe.bandBusForTrack(3), ChannelBus.guitar);
      expect(probe.bandBusForTrack(4), ChannelBus.piano);
      expect(probe.bandBusForTrack(5), ChannelBus.keys2);
      expect(probe.bandBusForTrack(6), ChannelBus.keys2);
      expect(probe.bandBusForTrack(7), ChannelBus.keys2);
      expect(probe.bandBusForTrack(8), ChannelBus.pad);

      // 2) 수동 뮤트 우선 (다이내믹 프리셋 변경에도 드럼/베이스 무음 유지)
      final c = ConsoleController(probe, [bandSong]);
      addTearDown(c.dispose);
      for (final bus in ChannelBus.values) {
        c.setChannel(bus, mute: bus != ChannelBus.drums);
      }
      c.togglePlay();
      final drumOnly = probe.renderInterleaved(128);
      expect(drumOnly.any((v) => v != 0), true);

      final mutedDrum = openDll();
      final cMuted = ConsoleController(mutedDrum, [bandSong]);
      addTearDown(cMuted.dispose);
      cMuted.setChannel(ChannelBus.drums, mute: true);
      for (final preset in Dynamics.values) {
        cMuted.setDynamics(preset);
        expect(cMuted.channelGain(ChannelBus.drums), 0);
      }
      cMuted.setDynamics(Dynamics.full);
      for (final bus in ChannelBus.values) {
        if (bus != ChannelBus.drums) cMuted.setChannel(bus, mute: true);
      }
      cMuted.togglePlay();
      expect(mutedDrum.renderInterleaved(128).every((v) => v == 0.0), true);

      // 3) 실시간 이조 시 드럼 출력 동일, 피아노 출력 변경 + panicStop 첫 프레임 0.0f
      final drumRef = openDll();
      drumRef.selectSong(bandSong, keepPad: false, vocalLevel: 0);
      drumRef.setBusStates({
        for (final b in ChannelBus.values)
          b: ChannelState(muted: b != ChannelBus.drums),
      }, Dynamics.full);
      drumRef.play();
      final drumShift = openDll();
      drumShift.selectSong(bandSong, keepPad: false, vocalLevel: 0);
      drumShift.setBusStates({
        for (final b in ChannelBus.values)
          b: ChannelState(muted: b != ChannelBus.drums),
      }, Dynamics.full);
      drumShift.play();
      drumShift.setTranspose(4);
      expect(drumShift.renderInterleaved(256), drumRef.renderInterleaved(256));

      final pianoRef = openDll();
      pianoRef.selectSong(bandSong, keepPad: false, vocalLevel: 0);
      pianoRef.setBusStates({
        for (final b in ChannelBus.values)
          b: ChannelState(muted: b != ChannelBus.piano),
      }, Dynamics.full);
      pianoRef.play();
      final pianoShift = openDll();
      pianoShift.selectSong(bandSong, keepPad: false, vocalLevel: 0);
      pianoShift.setBusStates({
        for (final b in ChannelBus.values)
          b: ChannelState(muted: b != ChannelBus.piano),
      }, Dynamics.full);
      pianoShift.play();
      pianoShift.setTranspose(4);
      expect(
        pianoShift.renderInterleaved(256),
        isNot(pianoRef.renderInterleaved(256)),
      );

      // 패드 + 빌드업 스웰 진행 중 panicStop 직후 첫 프레임부터 정확한 0.0f
      pianoShift.setPad(true, 'G');
      pianoShift.triggerBuildup();
      pianoShift.renderInterleaved(64);
      pianoShift.panicStop();
      expect(pianoShift.renderInterleaved(32).every((v) => v == 0.0), true);
    }, skip: !Platform.isWindows);

    test('WAVE_FORMAT_EXTENSIBLE(0xFFFE) WAV 준비 검사 허용·거부 경계', () {
      final dir = Directory.systemTemp.createTempSync('logosworship-qa-ext-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final pcm16 = File('${dir.path}/pcm16_ext.wav');
      final f32 = File('${dir.path}/f32_ext.wav');
      final shortFmt = File('${dir.path}/short_ext.wav');
      final badGuid = File('${dir.path}/bad_guid_ext.wav');
      final badValidBits = File('${dir.path}/bad_bits_ext.wav');
      writeExtWav(pcm16, subFormat: 1, bits: 16, validBits: 16);
      writeExtWav(f32, subFormat: 3, bits: 32, validBits: 32);
      writeExtWav(shortFmt, subFormat: 1, fmtSize: 16);
      writeExtWav(badGuid, subFormat: 1, badGuidTail: true);
      writeExtWav(badValidBits, subFormat: 1, bits: 16, validBits: 12);

      final backend = openDll();
      expect(
        backend
            .readiness(
              SetlistSong(
                id: 'p16',
                title: 'PCM16',
                audio: AudioPair(mrPath: pcm16.path),
              ),
            )
            .ready,
        true,
      );
      expect(
        backend
            .readiness(
              SetlistSong(
                id: 'f32',
                title: 'F32',
                audio: AudioPair(mrPath: f32.path),
              ),
            )
            .ready,
        true,
      );
      for (final invalid in [shortFmt, badGuid, badValidBits]) {
        expect(
          backend
              .readiness(
                SetlistSong(
                  id: 'bad',
                  title: 'BAD',
                  audio: AudioPair(mrPath: invalid.path),
                ),
              )
              .ready,
          false,
          reason: invalid.path,
        );
      }
      backend.selectSong(
        SetlistSong(
          id: 'f32',
          title: 'F32',
          audio: AudioPair(mrPath: f32.path),
        ),
        keepPad: false,
        vocalLevel: 0,
      );
      backend.play();
      expect(backend.renderInterleaved(128).any((v) => v != 0), true);
    }, skip: !Platform.isWindows);
  });

  group('결함 2건 수정 회귀: Pages 폴백/재빌드 트리거 & dispose UAF 방지', () {
    test('Pages 폴백 URL(/docs/update.json) 및 CI pages/builds 재빌드 트리거 확인', () {
      expect(
        kUpdateManifestFallbackUrl,
        'https://skypsj032-code.github.io/youth-worship-console/docs/update.json',
      );
      final workflow = File(
        '../.github/workflows/logosworship-android.yml',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      expect(
        workflow,
        contains(r'GITHUB_REPOSITORY: ${{ github.repository }}'),
      );
      final pushIdx = workflow.indexOf('git push origin HEAD:main');
      final pagesBuildIdx = workflow.indexOf(
        r'gh api -X POST "repos/${GITHUB_REPOSITORY}/pages/builds" || echo "Pages build request skipped or already queued."',
      );
      expect(pushIdx, greaterThan(-1));
      expect(pagesBuildIdx, greaterThan(pushIdx));
    });

    test(
      '실 DLL dispose() 이후 no-op 가드·mutator StateError·ConsoleController 안전 종료',
      () {
        const dll = 'native/audio_engine/build/worship_audio_engine.dll';
        final backend = NativeFfiAudioBackend.tryOpen(
          sampleRate: 8000,
          libraryPath: File(dll).absolute.path,
        )!;
        const dummySong = SetlistSong(
          id: 'dummy',
          title: '해제 테스트 곡',
          audio: AudioPair(mrPath: 'missing.wav'),
        );
        final controller = ConsoleController(backend, const [dummySong]);

        backend.dispose();

        // 안전 no-op / 기본값 반환
        expect(() => backend.panicStop(), returnsNormally);
        expect(() => backend.pollEvents(), returnsNormally);
        expect(() => backend.simulateRouteLost(), returnsNormally);
        expect(() => backend.onMemoryPressure(), returnsNormally);
        expect(backend.reclaimRetired(), 0);
        expect(backend.confirmRoute(), false);
        expect(backend.outputReady, false);

        // 활성 조회/mutator는 StateError('Native audio engine disposed') throw
        final disposedError = isA<StateError>().having(
          (e) => e.message,
          'message',
          'Native audio engine disposed',
        );
        expect(() => backend.readState(), throwsA(disposedError));
        expect(() => backend.renderInterleaved(16), throwsA(disposedError));
        expect(() => backend.play(), throwsA(disposedError));
        expect(() => backend.pause(), throwsA(disposedError));
        expect(() => backend.seek(0), throwsA(disposedError));
        expect(() => backend.setPad(true, 'G'), throwsA(disposedError));
        expect(
          () => backend.setMix(const {}, muteBacking: true),
          throwsA(disposedError),
        );
        expect(
          () => backend.fadeVocal(0.5, Duration.zero),
          throwsA(disposedError),
        );
        expect(() => backend.setLiveMode(true), throwsA(disposedError));
        expect(
          () => backend.setBusStates(const {}, Dynamics.full),
          throwsA(disposedError),
        );
        expect(
          () => backend.queueSection(0, loop: false, applyBeat: 0, token: 1),
          throwsA(disposedError),
        );
        expect(() => backend.cancelTransition(1), throwsA(disposedError));
        expect(() => backend.muteBackingKeepPad(), throwsA(disposedError));
        expect(
          () => backend.stageSong(
            dummySong,
            keepPad: false,
            vocalLevel: 0,
            continuePlaying: false,
          ),
          throwsA(disposedError),
        );

        // 이미 backend.dispose()된 뒤 ConsoleController.dispose() 호출 시 크래시 없음
        expect(() => controller.dispose(), returnsNormally);
      },
      skip: !Platform.isWindows,
    );
  });
}

class _PressureSpyBackend extends SimulatedAudioBackend {
  int memoryPressureCalls = 0;
  @override
  void onMemoryPressure() {
    memoryPressureCalls++;
  }
}

class _QaHttpClient implements UpdateHttpClient {
  _QaHttpClient(this._handler);
  final FutureOr<UpdateHttpResponse> Function(Uri) _handler;
  @override
  Future<UpdateHttpResponse> get(Uri uri) async => _handler(uri);
}

class _QaUpdaterNative extends UpdaterNative {
  _QaUpdaterNative(this.dir);
  final Directory? dir;
  String? hash;
  bool permitted = false;
  int permissionSettingsOpened = 0;
  @override
  bool get supported => true;
  @override
  Future<Map<Object?, Object?>> buildInfo() async => {
    'versionName': '1.0.1',
    'versionCode': 1,
  };
  @override
  Future<String?> cacheDir() async => dir?.path;
  @override
  Future<String?> sha256File(String path) async => hash;
  @override
  Future<bool> canInstallPackages() async => permitted;
  @override
  Future<bool> openInstallPermissionSettings() async {
    permissionSettingsOpened++;
    return true;
  }

  @override
  Future<String> installApkFile(String path) async =>
      permitted ? 'started' : 'permission';
}

class _QaStaticUpdater extends AppUpdater {
  _QaStaticUpdater({
    required super.native,
    required this.manifest,
    super.client,
  });
  final UpdateManifest manifest;
  @override
  Future<UpdateManifest?> fetchLatestManifest({
    Duration timeout = const Duration(seconds: 6),
  }) async => manifest;
}

class _QaDeferredUpdater extends AppUpdater {
  _QaDeferredUpdater({required super.native, required this.future});
  final Future<UpdateManifest?> future;
  @override
  Future<UpdateManifest?> fetchLatestManifest({
    Duration timeout = const Duration(seconds: 6),
  }) => future;
}

class _QaControllableUpdater extends AppUpdater {
  _QaControllableUpdater({required super.native, required this.manifest});
  final UpdateManifest manifest;
  Completer<DownloadOutcome>? nextDownload;
  void Function(int, int?)? lastProgress;
  bool Function()? lastCancelled;

  @override
  Future<UpdateManifest?> fetchLatestManifest({
    Duration timeout = const Duration(seconds: 6),
  }) async => manifest;

  @override
  Future<DownloadOutcome> download(
    UpdateManifest manifest, {
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) {
    lastProgress = onProgress;
    lastCancelled = isCancelled;
    return nextDownload!.future;
  }
}
