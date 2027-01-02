import 'dart:io';
import 'package:flutter/material.dart';
import '../core/app_updater.dart';
import '../core/console_controller.dart';
import 'app_update_screen.dart';

bool canPromptForUpdate(ConsoleController c) =>
    c.mode != ConsoleMode.live && !c.playing && !c.padOn;

Future<void> maybeShowStartupUpdatePrompt(
  BuildContext context, {
  required ConsoleController controller,
  required AppUpdater updater,
  required UpdateCheckSettings settings,
  bool forceInTest = false,
}) async {
  bool eligible() =>
      context.mounted &&
      canPromptForUpdate(controller) &&
      settings.autoCheckOnStart.value &&
      (ModalRoute.of(context)?.isCurrent ?? true);
  if ((!forceInTest && Platform.environment.containsKey('FLUTTER_TEST')) ||
      !eligible() ||
      !updater.native.supported) {
    return;
  }
  final info = await updater.native.buildInfo();
  if (!context.mounted || !eligible()) return;
  final code = info['versionCode'];
  final current = info['versionName'];
  if (code is! int || current is! String) return;
  final latest = await updater.fetchLatestManifest();
  if (!context.mounted ||
      !eligible() ||
      latest == null ||
      !latest.isNewerThan(code)) {
    return;
  }
  final action = await showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('새 업데이트가 있어요'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Chip(
                label: Text(
                  '${latest.versionsBehind(currentVersionCode: code, currentVersionName: current)}개 버전 차이',
                ),
              ),
              Text('현재 $current → 최신 ${latest.versionName}'),
              ...updateChangeWidgets(latest.changesSince(current)),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(dialog, 'update'),
          child: const Text('지금 업데이트'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialog, 'browser'),
          child: const Text('브라우저로 받기'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('나중에'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialog, 'disable'),
          child: const Text('시작할 때 자동 확인 끄기'),
        ),
      ],
    ),
  );
  if (!context.mounted || !canPromptForUpdate(controller)) return;
  if (action == 'update') {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AppUpdateScreen(
          updater: updater,
          settings: settings,
          initialManifest: latest,
          downloadOnOpen: true,
        ),
      ),
    );
  } else if (action == 'browser') {
    final opened = await updater.openBrowser(latest);
    if (context.mounted && !opened) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('브라우저를 열 수 없어요.')));
    }
  } else if (action == 'disable') {
    Future<void> save(bool value) async {
      try {
        await settings.setAutoCheckOnStart(value);
      } on Exception {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('자동 확인 설정을 저장하지 못했어요.')));
        }
      }
    }

    await save(false);
    if (context.mounted && !settings.autoCheckOnStart.value) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('시작할 때 업데이트 자동 확인을 껐어요.'),
          action: SnackBarAction(label: '되돌리기', onPressed: () => save(true)),
        ),
      );
    }
  }
}
