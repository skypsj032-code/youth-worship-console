import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logosworship_app/core/app_updater.dart';
import 'package:logosworship_app/core/console_controller.dart';
import 'package:logosworship_app/core/setlist_models.dart';
import 'package:logosworship_app/ui/app_update_screen.dart';
import 'package:logosworship_app/ui/startup_update_dialog.dart';

final sha = 'a' * 64;
const fixture = [0x50, 0x4b, 3, 4, 5, 6];

String metadata(int code) => jsonEncode({
  'versionName': '1.0.$code',
  'versionCode': code,
  'downloadUrl': 'https://example.com/app.apk',
  'sha256': sha,
  'notes': ['새 기능'],
  'changelog': [
    {
      'version': '1.0.$code',
      'changes': ['새 기능'],
    },
    {
      'version': '1.0.1',
      'changes': ['이전 기능'],
    },
  ],
});

class _Client implements UpdateHttpClient {
  _Client(this.request);
  final FutureOr<UpdateHttpResponse> Function(Uri) request;
  @override
  Future<UpdateHttpResponse> get(Uri uri) async => request(uri);
}

class _Native extends UpdaterNative {
  _Native([this.dir]);
  final Directory? dir;
  String? hash;
  bool permitted = false;
  String outcome = 'started';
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
  Future<String> installApkFile(String path) async => outcome;
}

UpdateHttpResponse response(String body) =>
    UpdateHttpResponse(200, Stream.value(utf8.encode(body)));

class _WidgetUpdater extends AppUpdater {
  _WidgetUpdater() : super(native: _Native());

  @override
  Future<UpdateManifest?> fetchLatestManifest({
    Duration timeout = const Duration(seconds: 6),
  }) async => UpdateManifest.parse(metadata(2));
}

void main() {
  test('병렬 매니페스트 선택과 누적 변경', () async {
    final a = Completer<UpdateHttpResponse>(),
        b = Completer<UpdateHttpResponse>();
    final requests = <String>[];
    final updater = AppUpdater(
      client: _Client((uri) {
        requests.add(uri.toString());
        return uri.toString() == kUpdateManifestUrl ? a.future : b.future;
      }),
    );
    final result = updater.fetchLatestManifest();
    expect(requests, [kUpdateManifestUrl, kUpdateManifestFallbackUrl]);
    a.complete(response(metadata(2)));
    b.complete(response(metadata(3)));
    final chosen = (await result)!;
    expect(chosen.versionCode, 3);
    expect(chosen.changesSince('1.0.1').single.version, '1.0.3');
    expect(chosen.olderChanges('1.0.1').single.version, '1.0.1');
    expect(
      chosen.versionsBehind(currentVersionCode: 1, currentVersionName: '1.0.1'),
      1,
    );
    expect(compareVersionNames('v1.10.0', '1.2.0'), greaterThan(0));
    expect(
      UpdateManifest.parse('{"versionName":"1.0.0","versionCode":1.5}'),
      isNull,
    );
    final tied = AppUpdater(
      client: _Client(
        (uri) => response(
          uri.toString() == kUpdateManifestUrl
              ? metadata(3)
              : metadata(3).replaceFirst('새 기능', '보조 URL'),
        ),
      ),
    );
    expect((await tied.fetchLatestManifest())!.notes, ['새 기능']);
  });

  test('스트리밍 진행률과 취소, HTML, 해시 불일치를 처리한다', () async {
    final dir = await Directory.systemTemp.createTemp(
      'logosworship-update-test-',
    );
    addTearDown(() => dir.delete(recursive: true));
    final native = _Native(dir)..hash = sha;
    List<List<int>> chunks = [
      fixture.take(2).toList(),
      fixture.skip(2).toList(),
    ];
    final updater = AppUpdater(
      native: native,
      client: _Client(
        (_) => UpdateHttpResponse(
          200,
          Stream.fromIterable(chunks),
          contentLength: chunks.fold<int>(0, (n, c) => n + c.length),
        ),
      ),
    );
    final manifest = UpdateManifest.parse(metadata(2))!;
    final progress = <int>[];
    final ok = await updater.download(
      manifest,
      onProgress: (n, total) {
        expect(total, 6);
        progress.add(n);
      },
    );
    expect(progress, [2, 6]);
    expect(ok.ok, true);
    expect(await File(ok.path!).readAsBytes(), fixture);
    await File(ok.path!).delete();
    var cancel = false;
    expect(
      (await updater.download(
        manifest,
        onProgress: (_, _) => cancel = true,
        isCancelled: () => cancel,
      )).status,
      'cancelled',
    );
    native.hash = 'b' * 64;
    expect((await updater.download(manifest)).status, 'mismatch');
    chunks = [utf8.encode('<html>Sign in</html>')];
    expect((await updater.download(manifest)).status, 'failed');
    expect(await Directory('${dir.path}/updates').list().toList(), isEmpty);
  });

  test('설치 권한 및 브라우저 폴백, 파일 설정 저장', () async {
    final dir = await Directory.systemTemp.createTemp(
      'logosworship-settings-test-',
    );
    addTearDown(() => dir.delete(recursive: true));
    final native = _Native(dir);
    final updater = AppUpdater(native: native);
    expect(
      await updater.install('test.apk'),
      UpdateInstallResult.needsPermission,
    );
    native.permitted = true;
    expect(await updater.install('test.apk'), UpdateInstallResult.started);
    native.outcome = 'fallback';
    expect(
      await updater.install('test.apk'),
      UpdateInstallResult.fallbackBrowser,
    );
    final repo = FileUpdateSettingsRepository(
      File('${dir.path}/settings.json'),
    );
    final settings = UpdateCheckSettings(repo);
    await settings.load();
    expect(settings.autoCheckOnStart.value, true);
    await settings.setAutoCheckOnStart(false);
    expect(await repo.load(), false);
    await settings.setAutoCheckOnStart(true);
    expect(await repo.load(), true);
  });

  testWidgets('라이브·재생·패드 중에는 시작 팝업을 띄우지 않는다', (tester) async {
    final c = ConsoleController(SimulatedAudioBackend(), [
      const SetlistSong(id: 'a', title: 'A'),
    ]);
    addTearDown(c.dispose);
    final updater = _WidgetUpdater();
    final settings = UpdateCheckSettings(InMemoryUpdateSettingsRepository());
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const Scaffold();
          },
        ),
      ),
    );
    Future<void> prompt() => maybeShowStartupUpdatePrompt(
      context,
      controller: c,
      updater: updater,
      settings: settings,
      forceInTest: true,
    );
    c.setMode(ConsoleMode.live);
    await prompt();
    c.setMode(ConsoleMode.rehearsal);
    c.togglePlay();
    await prompt();
    c.togglePlay();
    c.setPad(true);
    await prompt();
    await tester.pump();
    expect(find.text('새 업데이트가 있어요'), findsNothing);
    c.setPad(false);
    unawaited(prompt());
    await tester.pumpAndSettle();
    expect(find.text('새 업데이트가 있어요'), findsOneWidget);
    await tester.tap(find.text('나중에'));
    await tester.pumpAndSettle();
  });

  testWidgets('업데이트 확인 화면에 버전, 변경 기록, 스위치를 표시한다', (tester) async {
    final repo = InMemoryUpdateSettingsRepository();
    await tester.pumpWidget(
      MaterialApp(
        home: AppUpdateScreen(
          updater: _WidgetUpdater(),
          settings: UpdateCheckSettings(repo),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('현재 1.0.1 → 최신 1.0.2'), findsOneWidget);
    expect(find.text('업데이트'), findsOneWidget);
    await tester.tap(find.text('이전 버전 기록'));
    await tester.pumpAndSettle();
    expect(find.text('• 이전 기능'), findsOneWidget);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(repo.enabled, false);
  });
}
