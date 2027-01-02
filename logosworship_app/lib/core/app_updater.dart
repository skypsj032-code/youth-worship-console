import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const kUpdateManifestUrl =
    'https://raw.githubusercontent.com/skypsj032-code/youth-worship-console/main/docs/update.json';
const kUpdateManifestFallbackUrl =
    'https://skypsj032-code.github.io/youth-worship-console/docs/update.json';

final RegExp _kValidVersionNamePattern = RegExp(r'^[vV]?\d+(\.\d+)*$');

/// 5.26.226: true when [version] is a dotted numeric version (optional leading v).
bool isValidVersionName(String version) =>
    _kValidVersionNamePattern.hasMatch(version.trim());

/// 5.26.226: compares dotted versions such as 5.26.226 (a leading v is ignored).
/// Returns <0, 0, >0. Non-numeric parts count as 0.
int compareVersionNames(String a, String b) {
  List<int> parts(String v) => v
      .trim()
      .replaceFirst(RegExp(r'^[vV]'), '')
      .split('.')
      .map((p) => int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
      .toList();
  final pa = parts(a);
  final pb = parts(b);
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

class UpdateChangelogEntry {
  const UpdateChangelogEntry({required this.version, required this.changes});

  final String version;
  final List<String> changes;

  static List<UpdateChangelogEntry> parseList(Object? raw) {
    if (raw is! List) return const [];
    final out = <UpdateChangelogEntry>[];
    for (final item in raw) {
      if (item is Map) {
        final version = (item['version'] ?? item['versionName'] ?? '')
            .toString()
            .trim();
        final changesRaw = item['changes'] ?? item['notes'];
        final changes = changesRaw is List
            ? changesRaw
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList()
            : <String>[
                if (changesRaw != null &&
                    changesRaw.toString().trim().isNotEmpty)
                  changesRaw.toString().trim(),
              ];
        if (version.isEmpty && changes.isEmpty) continue;
        out.add(UpdateChangelogEntry(version: version, changes: changes));
      } else if (item is String && item.trim().isNotEmpty) {
        out.add(UpdateChangelogEntry(version: '', changes: [item.trim()]));
      }
    }
    return out;
  }
}

class UpdateManifest {
  const UpdateManifest({
    required this.versionName,
    required this.versionCode,
    this.driveFileId = '',
    this.downloadUrl = '',
    this.sha256 = '',
    this.notes = const [],
    this.changelog = const [],
  });

  final String versionName;
  final int versionCode;
  final String driveFileId;
  final String downloadUrl;
  final String sha256;
  final List<String> notes;

  /// 5.26.208: optional version-by-version changes in update.json.
  final List<UpdateChangelogEntry> changelog;

  /// Parses `update.json`. Returns null for invalid JSON or a missing versionCode.
  static UpdateManifest? parse(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final code = _asInt(decoded['versionCode']);
      if (code == null || code <= 0 || code > 2100000000) return null;
      if (decoded['versionName'] is! String ||
          !isValidVersionName(decoded['versionName'] as String)) {
        return null;
      }
      final notes = decoded['notes'];
      final changelog = decoded['changelog'];
      return UpdateManifest(
        versionName: (decoded['versionName'] ?? '').toString().trim(),
        versionCode: code,
        driveFileId: (decoded['driveFileId'] ?? '').toString().trim(),
        downloadUrl: (decoded['downloadUrl'] ?? '').toString().trim(),
        sha256: (decoded['sha256'] ?? '').toString().trim().toLowerCase(),
        notes: notes is List
            ? notes
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList()
            : const [],
        changelog: UpdateChangelogEntry.parseList(changelog),
      );
    } catch (_) {
      return null;
    }
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;

    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  bool isNewerThan(int currentVersionCode) => versionCode > currentVersionCode;

  /// 5.26.226: changelog entries newer than [currentVersionName], newest first.
  /// Falls back to [notes] when no newer versioned changelog entry is available
  /// (unless [currentVersionName] is already equal to or newer than [versionName]).
  List<UpdateChangelogEntry> changesSince(String currentVersionName) {
    final current = currentVersionName.trim();
    if (isValidVersionName(current)) {
      final matched =
          changelog
              .where(
                (entry) =>
                    isValidVersionName(entry.version) &&
                    entry.changes.isNotEmpty &&
                    compareVersionNames(entry.version, current) > 0,
              )
              .toList()
            ..sort((a, b) => compareVersionNames(b.version, a.version));
      if (matched.isNotEmpty) return matched;
      if (isValidVersionName(versionName) &&
          compareVersionNames(versionName, current) <= 0) {
        return const [];
      }
    }
    if (notes.isNotEmpty) {
      return [UpdateChangelogEntry(version: versionName, changes: notes)];
    }
    return const [];
  }

  /// 5.26.226: changelog entries at or older than [currentVersionName], newest first.
  List<UpdateChangelogEntry> olderChanges(String currentVersionName) {
    final current = currentVersionName.trim();
    if (!isValidVersionName(current)) return const [];
    final matched =
        changelog
            .where(
              (entry) =>
                  isValidVersionName(entry.version) &&
                  entry.changes.isNotEmpty &&
                  compareVersionNames(entry.version, current) <= 0,
            )
            .toList()
          ..sort((a, b) => compareVersionNames(b.version, a.version));
    return matched;
  }

  /// 5.26.226: number of versions behind latest. Returns 0 when up to date.
  int versionsBehind({
    required int currentVersionCode,
    String currentVersionName = '',
  }) {
    if (currentVersionCode <= 0 || !isNewerThan(currentVersionCode)) return 0;
    final current = currentVersionName.trim();
    if (isValidVersionName(current)) {
      final versionedCount = changelog
          .where(
            (entry) =>
                isValidVersionName(entry.version) &&
                entry.changes.isNotEmpty &&
                compareVersionNames(entry.version, current) > 0,
          )
          .length;
      if (versionedCount > 0) return versionedCount;
    }
    return versionCode - currentVersionCode;
  }

  /// Google Drive direct download URL (confirm=t skips the virus-scan page).
  static String driveDirectUrl(String fileId) =>
      'https://drive.usercontent.google.com/download?id=${Uri.encodeQueryComponent(fileId.trim())}&export=download&confirm=t';

  /// Prefer the uploaded Drive artifact, then fall back to the public release.
  String get resolvedDownloadUrl {
    if (driveFileId.isNotEmpty) return driveDirectUrl(driveFileId);
    if (downloadUrl.isNotEmpty) return downloadUrl;
    return '';
  }

  /// Browser fallback page (Drive file view or the download URL).
  String get browserUrl {
    if (driveFileId.isNotEmpty) {
      return 'https://drive.google.com/file/d/${Uri.encodeComponent(driveFileId)}/view';
    }
    return downloadUrl;
  }
}

abstract interface class UpdateSettingsRepository {
  Future<bool> load();
  Future<void> save(bool enabled);
}

class FileUpdateSettingsRepository implements UpdateSettingsRepository {
  const FileUpdateSettingsRepository(this.file);
  final File file;

  @override
  Future<bool> load() async {
    try {
      return jsonDecode(await file.readAsString()) as bool;
    } on Exception {
      return true;
    } on TypeError {
      return true;
    }
  }

  @override
  Future<void> save(bool enabled) async {
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(enabled), flush: true);
    await temporary.rename(file.path);
  }
}

class InMemoryUpdateSettingsRepository implements UpdateSettingsRepository {
  InMemoryUpdateSettingsRepository([this.enabled = true]);
  bool enabled;
  @override
  Future<bool> load() async => enabled;
  @override
  Future<void> save(bool enabled) async => this.enabled = enabled;
}

class UpdateCheckSettings {
  UpdateCheckSettings(this.repository);
  final UpdateSettingsRepository repository;
  final autoCheckOnStart = ValueNotifier(true);
  Future<void> _pending = Future<void>.value();

  Future<void> load() async => autoCheckOnStart.value = await repository.load();

  Future<void> setAutoCheckOnStart(bool value) async {
    final previous = autoCheckOnStart.value;
    autoCheckOnStart.value = value;
    final write = _pending.then((_) => repository.save(value));
    _lastWrite = write;
    _pending = write.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    try {
      await write;
    } on Exception {
      if (identical(write, _lastWrite)) autoCheckOnStart.value = previous;
      rethrow;
    }
  }

  Future<void>? _lastWrite;
}

Uri? _https(String url) {
  final uri = Uri.tryParse(url);
  return uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? uri
      : null;
}

class UpdateHttpResponse {
  const UpdateHttpResponse(
    this.statusCode,
    this.body, {
    this.contentLength,
    this.contentType,
    this.close,
  });
  final int statusCode;
  final Stream<List<int>> body;
  final int? contentLength;
  final String? contentType;
  final void Function()? close;
}

abstract interface class UpdateHttpClient {
  Future<UpdateHttpResponse> get(Uri uri);
}

class DartIoUpdateHttpClient implements UpdateHttpClient {
  const DartIoUpdateHttpClient();

  @override
  Future<UpdateHttpResponse> get(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      for (var redirects = 0; redirects < 6; redirects++) {
        if (_https(uri.toString()) == null) {
          throw const FormatException('HTTPS required');
        }
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close().timeout(
          const Duration(seconds: 10),
        );
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location != null &&
            [301, 302, 303, 307, 308].contains(response.statusCode)) {
          final subscription = response.listen(null);
          await subscription.cancel();
          uri = uri.resolve(location);
          continue;
        }
        return UpdateHttpResponse(
          response.statusCode,
          response,
          contentLength: response.contentLength < 0
              ? null
              : response.contentLength,
          contentType: response.headers.contentType?.mimeType,
          close: () => client.close(force: true),
        );
      }
      throw const FormatException('Too many redirects');
    } catch (_) {
      client.close(force: true);
      rethrow;
    }
  }
}

class UpdaterNative {
  const UpdaterNative();
  static const _channel = MethodChannel('logosworship/updater');
  bool get supported => defaultTargetPlatform == TargetPlatform.android;

  Future<T?> _call<T>(String method, [Map<String, Object>? args]) async {
    if (!supported) return null;
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<Map<Object?, Object?>> buildInfo() async =>
      await _call<Map<Object?, Object?>>('getAppBuildInfo') ?? const {};
  Future<String?> cacheDir() => _call<String>('getCacheDirPath');
  Future<String?> sha256File(String path) =>
      _call<String>('sha256File', {'path': path});
  Future<bool> canInstallPackages() async =>
      await _call<bool>('canInstallPackages') ?? false;
  Future<bool> openInstallPermissionSettings() async =>
      await _call<bool>('openInstallPermissionSettings') ?? false;
  Future<String> installApkFile(String path) async =>
      await _call<String>('installApkFile', {'path': path}) ?? 'unavailable';
  Future<bool> openExternalUrl(String url) async =>
      await _call<bool>('openExternalUrl', {'url': url}) ?? false;
}

enum UpdateInstallResult {
  started,
  needsPermission,
  fallbackBrowser,
  unavailable,
}

class DownloadOutcome {
  const DownloadOutcome(this.status, {this.path, this.message});
  final String status;
  final String? path, message;
  bool get ok => status == 'ok';
}

class AppUpdater {
  AppUpdater({UpdateHttpClient? client, this.native = const UpdaterNative()})
    : _client = client ?? const DartIoUpdateHttpClient();
  final UpdateHttpClient _client;
  final UpdaterNative native;
  static final _sha = RegExp(r'^[a-fA-F0-9]{64}$');
  static const _maxApkBytes = 1024 * 1024 * 1024;

  Future<UpdateManifest?> fetchLatestManifest({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    Future<UpdateManifest?> fetch(String url) async {
      UpdateHttpResponse? response;
      var expired = false;
      try {
        response = await _client
            .get(Uri.parse(url))
            .then((result) {
              if (expired) result.close?.call();
              return result;
            })
            .timeout(
              timeout,
              onTimeout: () {
                expired = true;
                throw TimeoutException('update manifest');
              },
            );
        if (response.statusCode != 200) return null;
        final bytes = <int>[];
        await for (final chunk in response.body.timeout(timeout)) {
          if (bytes.length + chunk.length > 256 * 1024) return null;
          bytes.addAll(chunk);
        }
        return UpdateManifest.parse(utf8.decode(bytes));
      } on Exception {
        return null;
      } finally {
        response?.close?.call();
      }
    }

    final [primary, fallback] = await Future.wait([
      fetch(kUpdateManifestUrl),
      fetch(kUpdateManifestFallbackUrl),
    ]);
    if (primary == null) return fallback;
    return fallback != null && fallback.versionCode > primary.versionCode
        ? fallback
        : primary;
  }

  Future<DownloadOutcome> download(
    UpdateManifest manifest, {
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final uri = _https(manifest.resolvedDownloadUrl);
    if (uri == null || !_sha.hasMatch(manifest.sha256)) {
      return const DownloadOutcome(
        'failed',
        message: '검증된 다운로드가 아직 준비되지 않았어요.',
      );
    }
    var verified = false;
    bool cancelled() => isCancelled?.call() ?? false;
    File? file;
    UpdateHttpResponse? response;
    try {
      if (cancelled()) return const DownloadOutcome('cancelled');
      final cache = await native.cacheDir();
      if (cache == null) {
        return const DownloadOutcome('failed', message: '업데이트 저장 공간을 찾지 못했어요.');
      }
      response = await _client.get(uri);
      final total = response.contentLength;
      if (response.statusCode != 200 ||
          (total != null && total > _maxApkBytes) ||
          response.contentType?.toLowerCase().startsWith('text/html') == true) {
        return const DownloadOutcome('failed', message: 'APK 파일을 받지 못했어요.');
      }

      final directory = await Directory(
        '$cache/updates',
      ).create(recursive: true);
      final suffix = Random.secure().nextInt(1 << 31);
      file = File(
        '${directory.path}/logosworship-${manifest.versionCode}-$suffix.apk',
      );
      final sink = await file.open(mode: FileMode.write);
      final header = <int>[];
      const signature = [0x50, 0x4b, 3, 4];
      var received = 0;
      try {
        await for (final chunk in response.body.timeout(
          const Duration(seconds: 15),
        )) {
          if (cancelled()) return const DownloadOutcome('cancelled');
          if (received + chunk.length > _maxApkBytes) {
            throw const FormatException('APK exceeds size limit');
          }
          if (header.length < 4) {
            header.addAll(chunk.take(4 - header.length));
            if (header.length == 4 && !listEquals(header, signature)) {
              return const DownloadOutcome(
                'failed',
                message: 'APK 대신 웹 페이지 또는 다른 파일이 내려왔어요.',
              );
            }
          }
          await sink.writeFrom(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
      } finally {
        await sink.close();
      }
      if (cancelled()) return const DownloadOutcome('cancelled');
      if (header.length != 4 || (total != null && total != received)) {
        return const DownloadOutcome('failed', message: '다운로드가 완료되지 않았어요.');
      }
      final actual = await native.sha256File(file.absolute.path);
      if (cancelled()) return const DownloadOutcome('cancelled');
      if (actual?.toLowerCase() != manifest.sha256.toLowerCase()) {
        return const DownloadOutcome(
          'mismatch',
          message: '파일 검증(SHA-256)에 실패해 삭제했어요.',
        );
      }
      verified = true;
      return DownloadOutcome('ok', path: file.absolute.path);
    } on Exception {
      return cancelled()
          ? const DownloadOutcome('cancelled')
          : const DownloadOutcome('failed', message: '다운로드 중 연결이 끊겼어요.');
    } finally {
      response?.close?.call();
      if (!verified && file != null) {
        try {
          await file.delete();
        } on FileSystemException {
          // The file may not have been created yet.
        }
      }
    }
  }

  Future<UpdateInstallResult> install(String path) async {
    if (!native.supported) return UpdateInstallResult.unavailable;
    if (!await native.canInstallPackages()) {
      return UpdateInstallResult.needsPermission;
    }
    return switch (await native.installApkFile(path)) {
      'started' => UpdateInstallResult.started,
      'permission' => UpdateInstallResult.needsPermission,
      'unavailable' => UpdateInstallResult.unavailable,
      _ => UpdateInstallResult.fallbackBrowser,
    };
  }

  Future<bool> openBrowser(UpdateManifest manifest) async {
    final uri = _https(manifest.browserUrl);
    return uri != null && await native.openExternalUrl(uri.toString());
  }
}
