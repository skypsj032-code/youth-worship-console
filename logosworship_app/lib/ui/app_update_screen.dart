import 'dart:async';
import 'package:flutter/material.dart';
import '../core/app_updater.dart';
import '../core/release_notes.dart';

class AppUpdateScreen extends StatefulWidget {
  const AppUpdateScreen({
    super.key,
    required this.updater,
    required this.settings,
    this.initialManifest,
    this.downloadOnOpen = false,
  });
  final AppUpdater updater;
  final UpdateCheckSettings settings;
  final UpdateManifest? initialManifest;
  final bool downloadOnOpen;

  @override
  State<AppUpdateScreen> createState() => _AppUpdateScreenState();
}

class _AppUpdateScreenState extends State<AppUpdateScreen> {
  UpdateManifest? latest;
  String current = '—';
  int? code;
  bool checking = false, downloading = false, cancelled = false;
  double? progress;
  String? message, verifiedPath;
  AppUpdater get updater => widget.updater;

  @override
  void initState() {
    super.initState();
    unawaited(_check(first: true));
  }

  Future<void> _check({bool first = false}) async {
    setState(() {
      checking = true;
      message = null;
      verifiedPath = null;
    });
    final results = await Future.wait<Object?>([
      updater.native.buildInfo(),
      if (first && widget.initialManifest != null)
        Future.value(widget.initialManifest)
      else
        updater.fetchLatestManifest(),
    ]);
    if (!mounted) return;
    final info = results.first as Map;
    setState(() {
      current = info['versionName']?.toString() ?? '—';
      code = info['versionCode'] is int ? info['versionCode'] as int : null;
      latest = results.last as UpdateManifest?;
      checking = false;
      if (code == null) message = '설치된 앱 버전을 확인할 수 없어요.';
      if (latest == null && message == null) message = '최신 버전을 확인하지 못했어요.';
    });
    if (first && widget.downloadOnOpen && available) await _download();
  }

  bool get available => code != null && (latest?.isNewerThan(code!) ?? false);

  Future<void> _install(String path) async {
    final result = await updater.install(path);
    if (!mounted) return;
    setState(
      () => message = switch (result) {
        UpdateInstallResult.started => 'Android 설치 화면을 열었어요.',
        UpdateInstallResult.needsPermission => '이 앱의 설치 권한을 허용한 뒤 다시 설치하세요.',
        UpdateInstallResult.fallbackBrowser =>
          '설치 화면을 열지 못했어요. 브라우저로 받기를 이용하세요.',
        UpdateInstallResult.unavailable => '이 기기에서 설치를 시작할 수 없어요.',
      },
    );
    if (result == UpdateInstallResult.needsPermission) {
      await updater.native.openInstallPermissionSettings();
    }
  }

  Future<void> _download() async {
    final manifest = latest;
    if (manifest == null || !available || downloading) return;
    if (verifiedPath case final String path) {
      await _install(path);
      return;
    }
    setState(() {
      downloading = true;
      cancelled = false;
      progress = null;
      message = null;
    });
    final result = await updater.download(
      manifest,
      isCancelled: () => cancelled || !mounted,
      onProgress: (bytes, total) {
        if (mounted) {
          setState(
            () => progress = total == null || total == 0
                ? null
                : (bytes / total).clamp(0, 1),
          );
        }
      },
    );
    if (!mounted) return;
    setState(() {
      downloading = false;
      verifiedPath = result.path;
      message = result.status == 'cancelled' ? '다운로드를 취소했어요.' : result.message;
    });
    if (result.path case final String path) await _install(path);
  }

  @override
  Widget build(BuildContext context) {
    final manifest = latest;
    final older =
        manifest?.olderChanges(current) ??
        [
          for (final entry in kReleaseNotes.entries)
            if (isValidVersionName(current) &&
                compareVersionNames(entry.key, current) <= 0)
              UpdateChangelogEntry(version: entry.key, changes: entry.value),
        ];
    return Scaffold(
      appBar: AppBar(title: const Text('업데이트 확인')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Chip(
              label: Text(
                checking
                    ? '확인 중'
                    : available
                    ? '새 업데이트'
                    : manifest != null && code != null
                    ? '최신 상태'
                    : '확인 필요',
              ),
            ),
          ),
          Text('현재 $current → 최신 ${manifest?.versionName ?? '—'}'),
          if (message != null) Text(message!),
          if (manifest != null && available)
            ...updateChangeWidgets(manifest.changesSince(current)),
          if (older.isNotEmpty)
            ExpansionTile(
              title: const Text('이전 버전 기록'),
              children: updateChangeWidgets(older),
            ),
          if (checking || downloading)
            LinearProgressIndicator(value: downloading ? progress : null),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (available)
                FilledButton(
                  onPressed:
                      downloading || manifest!.resolvedDownloadUrl.isEmpty
                      ? null
                      : _download,
                  child: const Text('업데이트'),
                ),
              if (downloading)
                OutlinedButton(
                  onPressed: () => setState(() => cancelled = true),
                  child: const Text('취소'),
                ),
              OutlinedButton(
                onPressed: checking || downloading ? null : _check,
                child: const Text('다시 확인'),
              ),
              if (manifest != null && manifest.browserUrl.isNotEmpty)
                OutlinedButton(
                  onPressed: downloading
                      ? null
                      : () async {
                          final opened = await updater.openBrowser(manifest);
                          if (mounted && !opened) {
                            setState(() => message = '브라우저를 열 수 없어요.');
                          }
                        },
                  child: const Text('브라우저로 받기'),
                ),
            ],
          ),
          ValueListenableBuilder<bool>(
            valueListenable: widget.settings.autoCheckOnStart,
            builder: (_, enabled, _) => SwitchListTile(
              title: const Text('앱 시작 시 업데이트 자동 확인'),
              value: enabled,
              onChanged: (value) async {
                try {
                  await widget.settings.setAutoCheckOnStart(value);
                } on Exception {
                  if (mounted) setState(() => message = '자동 확인 설정을 저장하지 못했어요.');
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}

List<Widget> updateChangeWidgets(List<UpdateChangelogEntry> entries) => [
  for (final entry in entries) ...[
    if (entry.version.isNotEmpty)
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text('v${entry.version}'),
      ),
    for (final line in entry.changes)
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Text('• $line'),
      ),
  ],
];
