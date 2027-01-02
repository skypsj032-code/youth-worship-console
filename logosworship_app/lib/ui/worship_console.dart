import 'dart:async';
import 'package:flutter/material.dart';
import '../core/app_updater.dart';
import '../core/console_controller.dart';
import 'app_update_screen.dart';
import 'startup_update_dialog.dart';
import '../core/lyrics_section_engine.dart';
import '../core/setlist_models.dart';
import 'rehearsal_editor.dart';

enum _ChordView { names, numbers, hidden }

class WorshipConsole extends StatefulWidget {
  const WorshipConsole({
    super.key,
    required this.controller,
    this.updater,
    this.updateSettings,
  });
  final AppUpdater? updater;
  final UpdateCheckSettings? updateSettings;
  final ConsoleController controller;
  @override
  State<WorshipConsole> createState() => _WorshipConsoleState();
}

class _WorshipConsoleState extends State<WorshipConsole>
    with WidgetsBindingObserver {
  ConsoleController get c => widget.controller;
  late final StreamSubscription<void> subscription;
  Timer? timer;
  bool _startupChecked = false;
  bool _backgrounded = false;
  final watch = Stopwatch();
  Duration last = Duration.zero;
  _ChordView chordView = _ChordView.names;
  LyricSheet? cachedSheet;
  List<LyricLine> orderedLyrics = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _backgrounded =
        state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
    subscription = c.changes.listen((_) {
      _scheduleStartupUpdate();
      _syncClock();
      setState(() {});
    });
    _syncClock();
    _scheduleStartupUpdate();
  }

  void _scheduleStartupUpdate() {
    final updater = widget.updater;
    final settings = widget.updateSettings;
    if (_startupChecked ||
        updater == null ||
        settings == null ||
        !canPromptForUpdate(c)) {
      return;
    }
    _startupChecked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!canPromptForUpdate(c)) {
        _startupChecked = false;
        return;
      }
      unawaited(
        maybeShowStartupUpdatePrompt(
          context,
          controller: c,
          updater: updater,
          settings: settings,
        ),
      );
    });
  }

  void _syncClock() {
    if (_backgrounded || !c.needsClock) {
      timer?.cancel();
      timer = null;
      watch.stop();
      return;
    }
    if (timer != null) return;
    watch.reset();
    watch.start();
    last = Duration.zero;
    timer = Timer.periodic(const Duration(milliseconds: 40), (_) {
      final elapsed = watch.elapsed;
      final delta = elapsed - last;
      last = elapsed;
      c.advance(delta);
    });
  }

  @override
  void didHaveMemoryPressure() {
    cachedSheet = null;
    orderedLyrics = const [];
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    c.handleMemoryPressure();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _backgrounded = true;
      _syncClock();
    } else if (state == AppLifecycleState.resumed) {
      _backgrounded = false;
      c.advance(Duration.zero);
      _syncClock();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    subscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final live = c.mode == ConsoleMode.live;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _header(live),
            Expanded(
              child: LayoutBuilder(
                builder: (context, limits) {
                  final wide =
                      limits.maxWidth >= 840 &&
                      MediaQuery.orientationOf(context) ==
                          Orientation.landscape;
                  if (wide && live) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: 190,
                          child: ListView(
                            padding: const EdgeInsets.all(12),
                            children: [
                              Text(
                                '셋리스트',
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                              for (final (i, song) in c.songs.indexed)
                                ListTile(
                                  selected: i == c.index,
                                  title: Text(song.title),
                                  subtitle: Text(song.key),
                                  onTap: () => c.moveSong(i - c.index),
                                ),
                            ],
                          ),
                        ),
                        Expanded(child: _liveContent()),
                        SizedBox(width: 260, child: _Mixer(controller: c)),
                      ],
                    );
                  }
                  if (live) return _liveContent();
                  return RehearsalEditor(
                    controller: c,
                    key: ValueKey(c.song.id),
                  );
                },
              ),
            ),
            if (live && c.song.source == SongSource.audioTrack)
              ColoredBox(
                color: const Color(0xff17262c),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: _vocal(),
                ),
              ),
            _transport(),
          ],
        ),
      ),
    );
  }

  Widget _header(bool live) => Material(
    color: const Color(0xff17262c),
    elevation: 3,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.graphic_eq, color: Color(0xff76e2bc)),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.song.title,
                      style: Theme.of(context).textTheme.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '${c.currentKey} · ${c.song.bpm} BPM · ${c.song.source == SongSource.audioTrack ? '음원 반주' : '어플 밴드'}',
                    ),
                  ],
                ),
              ),
              if (!live &&
                  widget.updater != null &&
                  widget.updateSettings != null)
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => AppUpdateScreen(
                        updater: widget.updater!,
                        settings: widget.updateSettings!,
                      ),
                    ),
                  ),
                  child: const Text('업데이트'),
                ),
              OutlinedButton(
                onPressed: () =>
                    c.setMode(live ? ConsoleMode.rehearsal : ConsoleMode.live),
                child: Text(live ? '리허설/준비' : '라이브 모드'),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              _Badge(
                c.allOfflineReady ? Icons.offline_pin : Icons.warning_amber,
                c.allOfflineReady ? '오프라인 준비' : '오프라인 미준비',
              ),
              _Badge(
                Icons.screen_lock_portrait,
                c.backend.wakeLock ? '화면 유지 ON' : '화면 유지 미확인',
              ),
              _Badge(
                Icons.do_not_disturb_on_outlined,
                c.backend.doNotDisturb ? '방해금지 ON' : '방해금지 미확인',
              ),
              _Badge(Icons.speaker, c.backend.outputLabel),
            ],
          ),
          if (live)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.tonal(
                      onPressed: c.muteBackingKeepPad,
                      child: Text(c.backingMuted ? '반주 뮤트 중' : '반주 뮤트 (패드 유지)'),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(child: _PanicButton(onStop: c.panicStop)),
                ],
              ),
            ),
          if ((c.blockedReason ?? c.storageWarning) case final reason?)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                reason,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _liveContent() => ListView(
    padding: const EdgeInsets.all(12),
    children: [
      _lyrics(),
      const SizedBox(height: 12),
      Text('섹션 이동 · 반복', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      if (c.song.sheet.sections.isEmpty) const Text('리허설에서 섹션을 추가하세요'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (i, section) in c.song.sheet.sections.indexed)
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(
                  color: c.queuedSection == i
                      ? Colors.amber
                      : c.activeSection == section
                      ? const Color(0xff76e2bc)
                      : Colors.white24,
                ),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(64, 56),
                    ),
                    onPressed: () => c.cueSection(i),
                    child: Text(
                      section.label + (c.queuedSection == i ? ' · 예약' : ''),
                    ),
                  ),
                  IconButton(
                    tooltip: '${section.label} 반복',
                    onPressed: () => c.cueSection(i, repeat: true),
                    isSelected: c.loopSection == i,
                    icon: const Icon(Icons.repeat),
                    selectedIcon: const Icon(Icons.repeat_on),
                  ),
                ],
              ),
            ),
        ],
      ),
      const SizedBox(height: 12),
      Text('다이내믹', style: Theme.of(context).textTheme.titleMedium),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final preset in Dynamics.values)
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(48, 56),
                backgroundColor: c.dynamics == preset
                    ? const Color(0xff26483e)
                    : null,
              ),
              onPressed: () => c.setDynamics(preset),
              child: Text(
                preset.label + (c.queuedDynamics == preset ? ' · 예약' : ''),
              ),
            ),
        ],
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton(
            onPressed: () => c.changeKey(-1),
            child: const Text('키 −'),
          ),
          OutlinedButton(
            onPressed: () => c.changeKey(1),
            child: Text(c.queuedTranspose == null ? '키 +' : '키 예약'),
          ),
          OutlinedButton(
            onPressed: () => c.setPad(!c.padOn),
            child: Text(c.padOn ? '패드 켜짐' : '패드 꺼짐'),
          ),
          OutlinedButton.icon(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              builder: (_) => FractionallySizedBox(
                heightFactor: .82,
                child: _Mixer(controller: c),
              ),
            ),
            icon: const Icon(Icons.tune),
            label: const Text('6채널 믹서'),
          ),
        ],
      ),
    ],
  );

  Widget _lyrics() => ValueListenableBuilder<PlaybackTick>(
    valueListenable: c.playbackTick,
    builder: (_, tick, _) => _lyricCard(tick),
  );

  Widget _lyricCard(PlaybackTick tick) {
    final sheet = c.song.sheet;
    if (!identical(cachedSheet, sheet)) {
      cachedSheet = sheet;
      orderedLyrics = sheet.lines.toList()
        ..sort(
          (a, b) => a.bar == b.bar
              ? a.beat.compareTo(b.beat)
              : a.bar.compareTo(b.bar),
        );
    }
    var cursor = 0;
    if (!c.countingIn) {
      var end = orderedLyrics.length;
      final bar = tick.bar, beat = tick.beat;
      while (cursor < end) {
        final middle = (cursor + end) ~/ 2;
        final line = orderedLyrics[middle];
        if (line.bar < bar || (line.bar == bar && line.beat <= beat)) {
          cursor = middle + 1;
        } else {
          end = middle;
        }
      }
    }
    final current = cursor == 0 ? null : orderedLyrics[cursor - 1];
    final next = cursor == orderedLyrics.length ? null : orderedLyrics[cursor];
    String render(String chord, int transpose) {
      final key = LyricsSectionEngine.transposeChord(c.song.key, transpose);
      final shifted = LyricsSectionEngine.transposeChord(
        chord,
        transpose,
        flats: key.contains('b') || key == 'F',
      );
      return chordView == _ChordView.numbers
          ? LyricsSectionEngine.toNashville(shifted, key)
          : shifted;
    }

    final barChords = sheet.chords
        .where((entry) => entry.bar == tick.bar)
        .map((entry) => render(entry.chord, c.transpose))
        .toList();
    if (barChords.isEmpty && current != null) {
      barChords.addAll(
        current.chords.map((anchor) => render(anchor.chord, c.transpose)),
      );
    }
    final displayColor = chordView == _ChordView.numbers
        ? const Color(0xff38bdf8)
        : const Color(0xfffbbf24);
    final nextKey = c.queuedTranspose;
    final change = nextKey == null ? 0 : nextKey - c.transpose;
    final nextChords = next == null
        ? <String>[]
        : next.chords.map((anchor) => anchor.chord).toList();
    if (next != null && nextChords.isEmpty) {
      nextChords.addAll(
        sheet.chords
            .where((entry) => entry.bar == next.bar)
            .map((entry) => entry.chord),
      );
    }
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    c.countingIn
                        ? '예비박'
                        : c.inIntro
                        ? '전주 · ${tick.bar}마디'
                        : '${c.activeSection?.label ?? '곡 진행'} · ${tick.bar}마디 ${tick.pulse}박',
                  ),
                ),
                TextButton(
                  onPressed: () => setState(
                    () => chordView =
                        _ChordView.values[(chordView.index + 1) %
                            _ChordView.values.length],
                  ),
                  child: Text(switch (chordView) {
                    _ChordView.names => '코드명',
                    _ChordView.numbers => '1-4-5',
                    _ChordView.hidden => '숨김',
                  }),
                ),
              ],
            ),
            if (c.state == CueState.queued)
              const Text('다음 박에 적용', style: TextStyle(color: Colors.amber)),
            if (c.state == CueState.transitioning)
              const LinearProgressIndicator(),
            if (!c.countingIn && chordView != _ChordView.hidden)
              Text(
                barChords.isEmpty ? '—' : barChords.join('   '),
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(color: displayColor),
              ),
            const SizedBox(height: 8),
            Text(
              c.countingIn ? '첫 줄 대기' : current?.text ?? '가사 대기',
              style: Theme.of(
                context,
              ).textTheme.headlineSmall?.copyWith(color: Colors.white),
            ),
            if (chordView != _ChordView.hidden && nextChords.isNotEmpty)
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (change != 0)
                    Text(
                      change > 0 ? '↑+$change' : '↓$change',
                      style: const TextStyle(
                        color: Color(0xfffb923c),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  Text(
                    nextChords
                        .map((chord) => render(chord, nextKey ?? c.transpose))
                        .join('   '),
                    style: TextStyle(
                      color: change == 0
                          ? displayColor
                          : const Color(0xfffb923c),
                    ),
                  ),
                ],
              ),
            if (next != null)
              Text(
                next.text,
                style: Theme.of(
                  context,
                ).textTheme.bodyLarge?.copyWith(color: Colors.white60),
              ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value:
                  (tick.position / (c.song.totalBars * c.song.meter.barBeats))
                      .clamp(0, 1),
            ),
          ],
        ),
      ),
    );
  }

  Widget _vocal() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 8),
      ValueListenableBuilder<PlaybackTick>(
        valueListenable: c.playbackTick,
        builder: (_, tick, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              c.vocalAvailable
                  ? '보컬 ${(tick.effectiveVocal * 100).round()}%'
                  : '보컬 페어 미연결',
            ),
            if (tick.fadeProgress < 1)
              LinearProgressIndicator(value: tick.fadeProgress),
          ],
        ),
      ),
      Row(
        children: [
          for (final (label, value) in [('MR', 0.0), ('가이드', .35), ('AR', 1.0)])
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              onPressed: c.vocalAvailable && !c.stopped
                  ? () => c.setVocal(value)
                  : null,
              child: Text(
                label,
                style: TextStyle(
                  fontWeight: c.vocalTarget == value
                      ? FontWeight.bold
                      : FontWeight.normal,
                ),
              ),
            ),
          Expanded(
            child: Slider(
              value: c.vocalTarget,
              label: '${(100 * c.vocalTarget).round()}%',
              semanticFormatterCallback: (value) =>
                  '보컬 ${(100 * value).round()}%',
              onChanged: c.vocalAvailable && !c.stopped
                  ? (value) => c.setVocal(value, fadeDuration: Duration.zero)
                  : null,
            ),
          ),
        ],
      ),
    ],
  );

  Widget _transport() => Material(
    color: const Color(0xff17262c),
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: c.index > 0 ? () => c.moveSong(-1) : null,
              child: const Text('이전 곡'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton.icon(
              onPressed: c.togglePlay,
              icon: Icon(c.playing ? Icons.pause : Icons.play_arrow),
              label: Text(c.playing ? '일시정지' : '재생'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              onPressed: c.index + 1 < c.songs.length
                  ? () => c.moveSong(1)
                  : null,
              child: const Text('다음 곡'),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Badge extends StatelessWidget {
  const _Badge(this.icon, this.text);
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.white10,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13),
          const SizedBox(width: 4),
          Text(text, style: const TextStyle(fontSize: 11)),
        ],
      ),
    ),
  );
}

class _PanicButton extends StatefulWidget {
  const _PanicButton({required this.onStop});
  final VoidCallback onStop;
  @override
  State<_PanicButton> createState() => _PanicButtonState();
}

class _PanicButtonState extends State<_PanicButton> {
  Timer? hold;
  int? pointer;
  Offset? start;
  void _clear() {
    hold?.cancel();
    hold = null;
    pointer = null;
    start = null;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: '전체 정지',
    hint: '0.6초 길게 누르기',
    onLongPress: widget.onStop,
    child: Listener(
      key: const Key('panic-hold'),
      onPointerDown: (event) {
        if (pointer != null) return;
        pointer = event.pointer;
        start = event.position;
        hold = Timer(const Duration(milliseconds: 600), () {
          _clear();
          widget.onStop();
        });
        setState(() {});
      },
      onPointerUp: (event) {
        if (event.pointer == pointer) _clear();
      },
      onPointerCancel: (event) {
        if (event.pointer == pointer) _clear();
      },
      onPointerMove: (event) {
        if (event.pointer == pointer &&
            (event.position - start!).distance > 18) {
          _clear();
        }
      },
      child: Container(
        alignment: Alignment.center,
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: hold == null
              ? const Color(0xff702f35)
              : const Color(0xffa63d46),
          borderRadius: BorderRadius.circular(26),
        ),
        child: Text(
          hold == null ? '전체 정지 · 길게' : '계속 누르세요',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    ),
  );
  @override
  void dispose() {
    hold?.cancel();
    super.dispose();
  }
}

class _Mixer extends StatelessWidget {
  const _Mixer({required this.controller});
  final ConsoleController controller;
  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: controller.changes,
    builder: (context, _) {
      final c = controller;
      return SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (c.blockedReason == '길게 눌러 수동 뮤트를 해제하세요')
              const Material(
                key: Key('mixer-unmute-warning'),
                color: Color(0xff702f35),
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('길게 눌러 수동 뮤트를 해제하세요'),
                ),
              ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  Text('6채널 믹서', style: Theme.of(context).textTheme.titleLarge),
                  for (final bus in ChannelBus.values)
                    Builder(
                      builder: (context) {
                        final state = c.channels[bus]!;
                        final disabled = c.dynamics.gains[bus.index] == 0;
                        return Card(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        bus.name,
                                        style: TextStyle(
                                          color: disabled && !state.muted
                                              ? Colors.white54
                                              : null,
                                        ),
                                      ),
                                    ),
                                    if (state.muted)
                                      const Text(
                                        '수동 뮤트',
                                        style: TextStyle(
                                          color: Colors.redAccent,
                                        ),
                                      )
                                    else if (disabled)
                                      const Text(
                                        '프리셋 OFF',
                                        style: TextStyle(color: Colors.white54),
                                      ),
                                    IconButton(
                                      tooltip: '${bus.name} 뮤트',
                                      onPressed: () =>
                                          c.setChannel(bus, mute: !state.muted),
                                      onLongPress: state.muted
                                          ? () => c.setChannel(
                                              bus,
                                              mute: false,
                                              confirmLiveUnmute: true,
                                            )
                                          : null,
                                      icon: Icon(
                                        state.muted
                                            ? Icons.lock
                                            : Icons.volume_up,
                                        color: state.muted
                                            ? Colors.redAccent
                                            : null,
                                      ),
                                    ),
                                    if (c.mode == ConsoleMode.rehearsal)
                                      TextButton(
                                        onPressed: () => c.setChannel(
                                          bus,
                                          solo: !state.solo,
                                        ),
                                        child: Text(
                                          state.solo ? 'Solo ON' : 'Solo',
                                        ),
                                      ),
                                  ],
                                ),
                                Slider(
                                  value: state.fader,
                                  onChanged: (value) =>
                                      c.setChannel(bus, fader: value),
                                ),
                                LinearProgressIndicator(
                                  value: c.channelGain(bus),
                                ),
                                const SizedBox(height: 6),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}
