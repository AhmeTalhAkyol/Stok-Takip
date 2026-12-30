import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/app_database.dart';

/// GitHub Releases üzerinden bulunan yeni sürüm bilgisi.
class UpdateInfo {
  const UpdateInfo({
    required this.tagName,
    required this.version,
    required this.title,
    required this.notes,
    required this.downloadUrl,
    required this.releaseUrl,
    required this.isPrerelease,
    this.windowsDownloadUrl,
  });

  final String tagName;
  final String version;
  final String title;
  final String notes;
  final String downloadUrl;
  final String releaseUrl;
  final bool isPrerelease;
  final String? windowsDownloadUrl;
}

enum UpdateCheckStatus { available, upToDate, failed }

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.status,
    required this.currentVersion,
    this.update,
    this.error,
  });

  final UpdateCheckStatus status;
  final String currentVersion;
  final UpdateInfo? update;
  final String? error;
}

/// GitHub Releases API üzerinden uygulama içi güncelleme kontrolü.
class UpdateChecker {
  static const String repoOwner = 'AhmeTalhAkyol';
  static const String repoName = 'Stok-Takip-Releases';
  static const String _dismissedKey = 'dismissed_update_tag';

  /// Bulunan son kullanılabilir güncellemeyi uygulama genelinde paylaşır
  /// (ana ekranda tek tıkla güncelleme butonu gösterebilmek için).
  static final ValueNotifier<UpdateCheckResult?> availableUpdate =
      ValueNotifier<UpdateCheckResult?>(null);

  static Uri get _releasesUri => Uri.parse(
        'https://api.github.com/repos/$repoOwner/$repoName/releases?per_page=10',
      );

  /// Sürüm metninden (`v0.9.8+7`, `0.9.9-beta`, `v1.0.0`) ana 3 sayısal parçayı çıkarır.
  static List<int> parseVersionNumbers(String raw) {
    final cleaned = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final core = cleaned.split(RegExp(r'[+\-\s]')).first;
    final parts = core.split('.');
    return [
      for (var i = 0; i < 3; i++)
        i < parts.length ? (int.tryParse(parts[i]) ?? 0) : 0,
    ];
  }

  /// İki sürüm string'ini karşılaştırır: `a > b` ise >0, eşitse 0, `a < b` ise <0.
  static int compareVersions(String a, String b) {
    final pa = parseVersionNumbers(a);
    final pb = parseVersionNumbers(b);
    for (var i = 0; i < 3; i++) {
      if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
    }
    return 0;
  }

  /// GitHub `/releases` JSON yanıtından kurulu sürümden daha yeni olan en yüksek
  /// (draft olmayan) sürümü döndürür. Pre-release sürümleri de kapsar.
  static UpdateInfo? parseLatestFromReleasesJson(
    String jsonBody,
    String currentVersion,
  ) {
    final decoded = jsonDecode(jsonBody);
    if (decoded is! List) return null;

    UpdateInfo? best;
    for (final raw in decoded) {
      if (raw is! Map) continue;
      if (raw['draft'] == true) continue;
      final tag = (raw['tag_name'] as String?)?.trim() ?? '';
      if (tag.isEmpty) continue;
      if (compareVersions(tag, currentVersion) <= 0) continue;

      if (best != null && compareVersions(tag, best.tagName) <= 0) continue;

      final releaseUrl = (raw['html_url'] as String?)?.trim() ??
          'https://github.com/$repoOwner/$repoName/releases/tag/$tag';
      var downloadUrl = releaseUrl;
      String? windowsDownloadUrl;
      final assets = raw['assets'];
      if (assets is List) {
        for (final asset in assets) {
          if (asset is! Map) continue;
          final name = ((asset['name'] as String?) ?? '').toLowerCase();
          final url = (asset['browser_download_url'] as String?)?.trim() ?? '';
          if (url.isEmpty) continue;
          if (name.endsWith('.apk') && downloadUrl == releaseUrl) {
            downloadUrl = url;
          } else if (name.endsWith('.zip') &&
              (windowsDownloadUrl == null ||
                  !windowsDownloadUrl.toLowerCase().endsWith('.zip'))) {
            windowsDownloadUrl = url;
          } else if (name.endsWith('.exe') && windowsDownloadUrl == null) {
            windowsDownloadUrl = url;
          }
        }
      }

      final title = (raw['name'] as String?)?.trim();
      final notes = (raw['body'] as String?)?.trim() ?? '';
      best = UpdateInfo(
        tagName: tag,
        version: tag.replaceFirst(RegExp(r'^[vV]'), ''),
        title: (title == null || title.isEmpty) ? tag : title,
        notes: notes,
        downloadUrl: downloadUrl,
        releaseUrl: releaseUrl,
        isPrerelease: raw['prerelease'] == true,
        windowsDownloadUrl: windowsDownloadUrl,
      );
    }
    return best;
  }

  /// GitHub Releases'tan yeni sürüm kontrolü yapar.
  /// Çevrim dışıyken hata fırlatmaz; `UpdateCheckStatus.failed` döndürür.
  static Future<UpdateCheckResult> checkForUpdate({
    http.Client? client,
    String? currentVersionOverride,
  }) async {
    String currentVersion;
    if (currentVersionOverride != null) {
      currentVersion = currentVersionOverride;
    } else {
      try {
        final info = await PackageInfo.fromPlatform();
        currentVersion = info.version;
      } catch (_) {
        currentVersion = '0.0.0';
      }
    }

    final httpClient = client ?? http.Client();
    final shouldClose = client == null;
    try {
      final resp = await httpClient.get(
        _releasesUri,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'Stok-Takip-App',
        },
      ).timeout(const Duration(seconds: 6));

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.failed,
          currentVersion: currentVersion,
          error: 'HTTP ${resp.statusCode}',
        );
      }

      final latest = parseLatestFromReleasesJson(resp.body, currentVersion);
      if (latest == null) {
        availableUpdate.value = null;
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
        );
      }
      final result = UpdateCheckResult(
        status: UpdateCheckStatus.available,
        currentVersion: currentVersion,
        update: latest,
      );
      availableUpdate.value = result;
      return result;
    } catch (e) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.failed,
        currentVersion: currentVersion,
        error: '$e',
      );
    } finally {
      if (shouldClose) httpClient.close();
    }
  }

  static Future<String?> getDismissedTag(AppDatabase appDb) async {
    final rows = await appDb.db.query(
      'app_state',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [_dismissedKey],
    );
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  static Future<void> setDismissedTag(AppDatabase appDb, String tagName) async {
    await appDb.db.insert(
      'app_state',
      {'key': _dismissedKey, 'value': tagName},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Daha önce uygulama içi güncelleme için geçici klasöre indirilen
  /// `.apk`, `.zip`, `.part` ve güncelleyici script dosyalarını temizler.
  static Future<void> cleanupDownloadedApks() async {
    if (kIsWeb) return;
    try {
      final dir = await getTemporaryDirectory();
      if (!dir.existsSync()) return;
      for (final entity in dir.listSync()) {
        final name = p.basename(entity.path);
        if (entity is File &&
            name.startsWith('stok_takip_update_') &&
            (name.endsWith('.apk') ||
                name.endsWith('.apk.part') ||
                name.endsWith('.zip') ||
                name.endsWith('.zip.part') ||
                name.endsWith('.ps1'))) {
          try {
            await entity.delete();
          } catch (_) {}
        } else if (entity is Directory && name.startsWith('stok_takip_extract_')) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// Güncelleme dosyasını (`.apk` veya `.zip`) parça parça (stream) geçici klasöre indirir.
  /// İptal edilirse yarım dosyayı silip `null` döner.
  static Future<File?> downloadUpdateFile({
    required String url,
    required String tagName,
    required String extension,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    bool Function()? isCancelled,
  }) async {
    final safeTag = tagName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final dir = await getTemporaryDirectory();
    final finalPath = p.join(dir.path, 'stok_takip_update_$safeTag.$extension');
    final partPath = '$finalPath.part';
    final partFile = File(partPath);
    if (partFile.existsSync()) await partFile.delete();

    final client = http.Client();
    IOSink? sink;
    try {
      final req = http.Request('GET', Uri.parse(url));
      req.headers['User-Agent'] = 'Stok-Takip-App';
      final resp = await client.send(req).timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw StateError('İndirme başarısız (HTTP ${resp.statusCode})');
      }
      final total = resp.contentLength ?? -1;
      var received = 0;
      final fileSink = partFile.openWrite();
      sink = fileSink;

      await for (final chunk in resp.stream.timeout(const Duration(seconds: 30))) {
        if (isCancelled?.call() == true) {
          await fileSink.close();
          sink = null;
          if (partFile.existsSync()) await partFile.delete();
          return null;
        }
        fileSink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }

      await fileSink.flush();
      await fileSink.close();
      sink = null;

      final finalFile = File(finalPath);
      if (finalFile.existsSync()) await finalFile.delete();
      return await partFile.rename(finalPath);
    } catch (_) {
      await sink?.close();
      if (partFile.existsSync()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  /// Android için `.apk` dosyasını indirir.
  static Future<File?> downloadApk({
    required String url,
    required String tagName,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    bool Function()? isCancelled,
  }) =>
      downloadUpdateFile(
        url: url,
        tagName: tagName,
        extension: 'apk',
        onProgress: onProgress,
        isCancelled: isCancelled,
      );

  /// Windows PowerShell 5.1 çalıştırılabilir dosyasının tam yolunu döndürür.
  static String _resolvePowerShellExecutable() {
    final sysRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final fullPath = p.join(
      sysRoot,
      'System32',
      'WindowsPowerShell',
      'v1.0',
      'powershell.exe',
    );
    return File(fullPath).existsSync() ? fullPath : 'powershell.exe';
  }

  /// Windows güncelleme PowerShell scriptini oluşturur (test edilebilir).
  @visibleForTesting
  static String buildWindowsUpdateScript({
    required int parentPid,
    required String zipPath,
    required String extractDir,
    required String appDir,
    required String exePath,
    required String logPath,
  }) {
    String psEscape(String s) => s.replaceAll("'", "''");
    return '''
\$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
\$parentPid = $parentPid
\$zipPath = '${psEscape(zipPath)}'
\$extractDir = '${psEscape(extractDir)}'
\$appDir = '${psEscape(appDir)}'
\$exePath = '${psEscape(exePath)}'
\$logPath = '${psEscape(logPath)}'

try {
  try {
    Wait-Process -Id \$parentPid -Timeout 15 -ErrorAction SilentlyContinue
  } catch {}
  Start-Sleep -Milliseconds 600
  if ([System.IO.Directory]::Exists(\$extractDir)) {
    [System.IO.Directory]::Delete(\$extractDir, \$true)
  }
  [System.IO.Compression.ZipFile]::ExtractToDirectory(\$zipPath, \$extractDir)
  \$sourceRoot = \$extractDir
  \$topFiles = [System.IO.Directory]::GetFiles(\$extractDir)
  \$topDirs = [System.IO.Directory]::GetDirectories(\$extractDir)
  if (\$topFiles.Length -eq 0 -and \$topDirs.Length -eq 1) {
    \$sourceRoot = \$topDirs[0]
  }
  \$files = [System.IO.Directory]::GetFiles(\$sourceRoot, '*', [System.IO.SearchOption]::AllDirectories)
  for (\$attempt = 1; \$attempt -le 20; \$attempt++) {
    try {
      foreach (\$src in \$files) {
        \$rel = \$src.Substring(\$sourceRoot.Length).TrimStart('\\', '/')
        \$dst = [System.IO.Path]::Combine(\$appDir, \$rel)
        \$dstParent = [System.IO.Path]::GetDirectoryName(\$dst)
        if (-not [System.IO.Directory]::Exists(\$dstParent)) {
          [System.IO.Directory]::CreateDirectory(\$dstParent) | Out-Null
        }
        [System.IO.File]::Copy(\$src, \$dst, \$true)
      }
      break
    } catch {
      if (\$attempt -eq 20) { throw }
      Start-Sleep -Milliseconds 500
    }
  }
  try { [System.IO.Directory]::Delete(\$extractDir, \$true) } catch {}
  try { [System.IO.File]::Delete(\$zipPath) } catch {}
} catch {
  \$msg = \$_.Exception.Message
  try {
    [System.IO.File]::WriteAllText(\$logPath, (\$_.ToString()), [System.Text.Encoding]::UTF8)
  } catch {}
  try {
    \$wshell = New-Object -ComObject WScript.Shell
    \$wshell.Popup("Stok Takip güncellemesi tamamlanamadı:`n\$msg", 0, "Stok Takip Güncelleme Hatası", 16) | Out-Null
  } catch {}
}

if ([System.IO.File]::Exists(\$exePath)) {
  \$psi = New-Object System.Diagnostics.ProcessStartInfo
  \$psi.FileName = \$exePath
  \$psi.WorkingDirectory = \$appDir
  \$psi.UseShellExecute = \$true
  [System.Diagnostics.Process]::Start(\$psi) | Out-Null
}
''';
  }

  /// Windows'ta indirilen `.zip` paketini arka planda uygulama klasörünün üzerine
  /// açıp `stok_takip.exe`'yi otomatik yeniden başlatan güncelleyici scripti çalıştırır.
  /// Hedef klasör salt okunursa (ör. Program Files) otomatik UAC yönetici izni ister.
  static Future<void> applyWindowsZipUpdateAndRestart(
    File zipFile, {
    AppDatabase? appDb,
  }) async {
    final exePath = Platform.resolvedExecutable;
    final appDir = p.dirname(exePath);

    var needsElevation = false;
    final probe = File(p.join(appDir, '.stok_takip_update_probe'));
    try {
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
    } catch (_) {
      needsElevation = true;
    }

    final tempDir = await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final extractDir = p.join(tempDir.path, 'stok_takip_extract_$stamp');
    final scriptPath = p.join(tempDir.path, 'stok_takip_update_$stamp.ps1');
    final logPath = p.join(tempDir.path, 'stok_takip_update_error.log');

    final script = buildWindowsUpdateScript(
      parentPid: pid,
      zipPath: zipFile.path,
      extractDir: extractDir,
      appDir: appDir,
      exePath: exePath,
      logPath: logPath,
    );

    // Windows PowerShell 5.1 Türkçe/Unicode klasör yollarını doğru okuyabilsin
    // diye scripti UTF-8 BOM ile yazıyoruz.
    final bomBytes = <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(script)];
    await File(scriptPath).writeAsBytes(bomBytes, flush: true);

    final psExe = _resolvePowerShellExecutable();
    if (needsElevation) {
      String psEscape(String s) => s.replaceAll("'", "''");
      final quotedScriptPath = '"${psEscape(scriptPath)}"';
      final argList =
          "'-NoProfile','-WindowStyle','Hidden','-ExecutionPolicy','Bypass','-File','$quotedScriptPath'";
      final result = await Process.run(
        psExe,
        [
          '-NoProfile',
          '-WindowStyle',
          'Hidden',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          "Start-Process -FilePath '${psEscape(psExe)}' -ArgumentList @($argList) -Verb RunAs -WindowStyle Hidden",
        ],
      );
      if (result.exitCode != 0) {
        throw StateError(
          'Yönetici izni verilmediği için güncelleme başlatılamadı.',
        );
      }
    } else {
      await Process.start(
        psExe,
        [
          '-NoProfile',
          '-WindowStyle',
          'Hidden',
          '-ExecutionPolicy',
          'Bypass',
          '-File',
          scriptPath,
        ],
        mode: ProcessStartMode.detached,
      );
    }
    try {
      await appDb?.close();
    } catch (_) {}
    exit(0);
  }
}

/// Yeni sürüm bulunduğunda kullanıcıya gösterilen indirme penceresi.
Future<void> showUpdateDialog(
  BuildContext context, {
  required UpdateInfo info,
  required String currentVersion,
  required AppDatabase appDb,
  bool allowSkip = true,
}) async {
  final action = await showDialog<String>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      return AlertDialog(
        title: Row(
          children: [
            Icon(Icons.system_update, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(child: Text('Yeni Sürüm: ${info.tagName}')),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 340, maxWidth: 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Kurulu sürüm: v$currentVersion  →  Yeni sürüm: ${info.tagName}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (info.notes.isNotEmpty) ...[
                  const Divider(height: 18),
                  Text(info.notes, style: theme.textTheme.bodySmall),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (allowSkip)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'skip'),
              child: const Text('Bu Sürümü Atla'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'later'),
            child: const Text('Daha Sonra'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, 'download'),
            icon: const Icon(Icons.download),
            label: const Text('İndir ve Kur'),
          ),
        ],
      );
    },
  );

  if (action == 'skip') {
    await UpdateChecker.setDismissedTag(appDb, info.tagName);
    UpdateChecker.availableUpdate.value = null;
  } else if (action == 'download' && context.mounted) {
    await startAppUpdate(context, info: info, appDb: appDb);
  }
}

/// Tek tuşla güncelleme indirme ve kurulum akışını başlatır (Android `.apk` / Windows `.zip`).
Future<void> startAppUpdate(
  BuildContext context, {
  required UpdateInfo info,
  required AppDatabase appDb,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final isAndroidApk = !kIsWeb &&
      Platform.isAndroid &&
      info.downloadUrl.toLowerCase().endsWith('.apk');
  final isWindowsZip = !kIsWeb &&
      Platform.isWindows &&
      (info.windowsDownloadUrl?.toLowerCase().endsWith('.zip') ?? false);
  if (isAndroidApk || isWindowsZip) {
    await _showInAppDownloadDialog(
      context,
      info,
      isWindowsZip: isWindowsZip,
      appDb: appDb,
    );
  } else {
    final targetUrl = (!kIsWeb && Platform.isWindows)
        ? (info.windowsDownloadUrl ?? info.releaseUrl)
        : info.downloadUrl;
    final uri = Uri.tryParse(targetUrl);
    if (uri != null) {
      final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) {
        messenger.showSnackBar(
          const SnackBar(content: Text('İndirme bağlantısı açılamadı.')),
        );
      }
    }
  }
}

Future<void> _showInAppDownloadDialog(
  BuildContext context,
  UpdateInfo info, {
  required bool isWindowsZip,
  AppDatabase? appDb,
}) async {
  var cancelled = false;
  var started = false;
  var applying = false;
  var received = 0;
  var total = -1;
  String? errorMsg;

  String fmtMb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        if (!started) {
          started = true;
          Future<void>(() async {
            try {
              final file = await UpdateChecker.downloadUpdateFile(
                url: isWindowsZip ? info.windowsDownloadUrl! : info.downloadUrl,
                tagName: info.tagName,
                extension: isWindowsZip ? 'zip' : 'apk',
                isCancelled: () => cancelled,
                onProgress: (r, t) {
                  if (!ctx.mounted || cancelled) return;
                  setDialogState(() {
                    received = r;
                    total = t;
                  });
                },
              );
              if (!ctx.mounted) return;
              if (file == null) return;
              if (isWindowsZip) {
                setDialogState(() => applying = true);
                await UpdateChecker.applyWindowsZipUpdateAndRestart(
                  file,
                  appDb: appDb,
                );
              } else {
                Navigator.pop(ctx);
                final openRes = await OpenFilex.open(
                  file.path,
                  type: 'application/vnd.android.package-archive',
                );
                if (openRes.type != ResultType.done && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Kurulum başlatılamadı: ${openRes.message}')),
                  );
                }
              }
            } catch (e) {
              if (!ctx.mounted) return;
              setDialogState(() {
                applying = false;
                errorMsg = '$e';
              });
            }
          });
        }

        final progress = total > 0 ? (received / total).clamp(0.0, 1.0) : null;
        final pctText = progress != null ? '%${(progress * 100).round()}' : '';

        return AlertDialog(
          title: Text(
            errorMsg != null
                ? 'İndirme Hatası'
                : (applying ? 'Güncelleme Uygulanıyor' : 'Güncelleme İndiriliyor'),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (errorMsg == null) ...[
                Text(
                  applying
                      ? '${info.tagName} kuruluyor, uygulama otomatik yeniden başlatılacak...'
                      : '${info.tagName} indiriliyor... $pctText',
                ),
                const SizedBox(height: 12),
                LinearProgressIndicator(value: applying ? null : progress),
                const SizedBox(height: 8),
                if (!applying)
                  Text(
                    total > 0
                        ? '${fmtMb(received)} MB / ${fmtMb(total)} MB'
                        : '${fmtMb(received)} MB indirildi',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
              ] else ...[
                Text(
                  'Uygulama içi güncelleme tamamlanamadı:\n$errorMsg',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              ],
            ],
          ),
          actions: [
            if (errorMsg != null) ...[
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Kapat'),
              ),
              FilledButton(
                onPressed: () async {
                  Navigator.pop(ctx);
                  final uri = Uri.tryParse(info.releaseUrl);
                  if (uri != null) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                },
                child: const Text('Tarayıcıda Aç'),
              ),
            ] else if (!applying)
              TextButton(
                onPressed: () {
                  cancelled = true;
                  Navigator.pop(ctx);
                },
                child: const Text('İptal'),
              ),
          ],
        );
      },
    ),
  );
}
