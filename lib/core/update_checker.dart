import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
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
  });

  final String tagName;
  final String version;
  final String title;
  final String notes;
  final String downloadUrl;
  final String releaseUrl;
  final bool isPrerelease;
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
  static const String repoName = 'Stok-Takip';
  static const String _dismissedKey = 'dismissed_update_tag';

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
      final assets = raw['assets'];
      if (assets is List) {
        for (final asset in assets) {
          if (asset is! Map) continue;
          final name = ((asset['name'] as String?) ?? '').toLowerCase();
          final url = (asset['browser_download_url'] as String?)?.trim() ?? '';
          if (name.endsWith('.apk') && url.isNotEmpty) {
            downloadUrl = url;
            break;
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
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
        );
      }
      return UpdateCheckResult(
        status: UpdateCheckStatus.available,
        currentVersion: currentVersion,
        update: latest,
      );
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
}

/// Yeni sürüm bulunduğunda kullanıcıya gösterilen indirme penceresi.
Future<void> showUpdateDialog(
  BuildContext context, {
  required UpdateInfo info,
  required String currentVersion,
  required AppDatabase appDb,
  bool allowSkip = true,
}) async {
  final messenger = ScaffoldMessenger.of(context);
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
            label: const Text('APK İndir'),
          ),
        ],
      );
    },
  );

  if (action == 'skip') {
    await UpdateChecker.setDismissedTag(appDb, info.tagName);
  } else if (action == 'download') {
    final uri = Uri.tryParse(info.downloadUrl);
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
