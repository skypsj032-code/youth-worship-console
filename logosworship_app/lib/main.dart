import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core/app_updater.dart';
import 'core/console_controller.dart';
import 'core/lyrics_section_engine.dart';
import 'core/native_audio_backend.dart';
import 'core/setlist_models.dart';
import 'core/setlist_storage.dart';
import 'ui/worship_console.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final directory = await _dataDirectory();
  final repository = directory == null
      ? null
      : FileSetlistRepository(
          File('$directory${Platform.pathSeparator}setlist.json'),
        );
  final snapshot = await repository?.load();
  final updater = Platform.isAndroid ? AppUpdater() : null;
  final settings = updater == null
      ? null
      : UpdateCheckSettings(
          directory == null
              ? InMemoryUpdateSettingsRepository()
              : FileUpdateSettingsRepository(
                  File('$directory/update-settings.json'),
                ),
        );
  await settings?.load();
  runApp(
    LogosWorshipApp(
      repository: repository,
      snapshot: snapshot,
      updater: updater,
      updateSettings: settings,
      backend: NativeFfiAudioBackend.tryOpen(),
    ),
  );
}

Future<String?> _dataDirectory() async {
  if (Platform.isWindows) {
    final base =
        Platform.environment['LOCALAPPDATA'] ?? Platform.environment['APPDATA'];
    return base == null ? null : '$base${Platform.pathSeparator}LogosWorship';
  }
  try {
    return await const MethodChannel(
      'logosworship/storage',
    ).invokeMethod<String>('directory');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

class LogosWorshipApp extends StatefulWidget {
  const LogosWorshipApp({
    super.key,
    this.controller,
    this.repository,
    this.snapshot,
    this.backend,
    this.updater,
    this.updateSettings,
  });
  final ConsoleController? controller;
  final WorshipAudioBackend? backend;
  final AppUpdater? updater;
  final UpdateCheckSettings? updateSettings;
  final SetlistRepository? repository;
  final SetlistSnapshot? snapshot;
  @override
  State<LogosWorshipApp> createState() => _LogosWorshipAppState();
}

class _LogosWorshipAppState extends State<LogosWorshipApp> {
  late final controller =
      widget.controller ??
      ConsoleController(
        widget.backend ?? SimulatedAudioBackend(),
        widget.snapshot?.songs ??
            [
              SetlistSong(
                id: 'rehearsal-audio',
                title: '음원 반주 리허설',
                audio: const AudioPair(
                  mrPath: 'demo/mr.wav',
                  vocalPath: 'demo/vocal.wav',
                  aligned: true,
                ),
                sheet: LyricsSectionEngine.parse(
                  '[전주]\n| G | C |\n[벌스]\n오늘 여기 함께 모여\n[코러스]\n[G]한마음으로 [D/F#]노래해',
                  totalBars: 12,
                ),
                totalBars: 12,
              ),
              SetlistSong(
                id: 'rehearsal-band',
                title: '어플 밴드 리허설',
                source: SongSource.midiBand,
                key: 'C',
                bpm: 96,
                trackMapping: const {
                  0: ChannelBus.drums,
                  1: ChannelBus.bass,
                  2: ChannelBus.piano,
                },
                sheet: LyricsSectionEngine.parse(
                  '[전주]\n| C | G |\n[벌스]\n우리 걸음을 모아\n[코러스]\n[C]함께 [Am7]노래해',
                  totalBars: 16,
                ),
              ),
            ],
        repository: widget.repository,
        savedChannels: widget.snapshot?.channels ?? const {},
      );
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'LogosWorship',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff64deb4),
        brightness: Brightness.dark,
        surface: const Color(0xff10191e),
      ),
      scaffoldBackgroundColor: const Color(0xff10191e),
      useMaterial3: true,
      filledButtonTheme: const FilledButtonThemeData(
        style: ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(48, 48))),
      ),
      outlinedButtonTheme: const OutlinedButtonThemeData(
        style: ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(48, 48))),
      ),
      iconButtonTheme: const IconButtonThemeData(
        style: ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(48, 48))),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
    ),
    home: WorshipConsole(
      controller: controller,
      updater: widget.updater,
      updateSettings: widget.updateSettings,
    ),
  );
  @override
  void dispose() {
    if (widget.controller == null) controller.dispose();
    super.dispose();
  }
}
