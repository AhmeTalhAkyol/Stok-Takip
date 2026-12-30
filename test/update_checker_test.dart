import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/update_checker.dart';
import 'package:stok_takip/data/app_database.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('compareVersions semver karsilastirmasini dogru yapar', () {
    expect(UpdateChecker.compareVersions('v0.9.9', '0.9.8'), greaterThan(0));
    expect(UpdateChecker.compareVersions('v0.9.10', 'v0.9.9'), greaterThan(0));
    expect(UpdateChecker.compareVersions('1.0.0', '0.9.99'), greaterThan(0));
    expect(UpdateChecker.compareVersions('v0.9.8', '0.9.8+7'), 0);
    expect(UpdateChecker.compareVersions('0.9.7', '0.9.8'), lessThan(0));
  });

  test('parseLatestFromReleasesJson draft surumu atlar, pre-release ve APK assetini bulur', () {
    final payload = jsonEncode([
      {
        'tag_name': 'v0.9.10',
        'name': 'Taslak',
        'draft': true,
        'prerelease': false,
        'html_url': 'https://github.com/AhmeTalhAkyol/Stok-Takip/releases/tag/v0.9.10',
        'body': 'Taslak surum',
        'assets': [],
      },
      {
        'tag_name': 'v0.9.9',
        'name': 'Stok Takip v0.9.9',
        'draft': false,
        'prerelease': true,
        'html_url': 'https://github.com/AhmeTalhAkyol/Stok-Takip/releases/tag/v0.9.9',
        'body': '- Guncelleme bildirimi\n- Rapor paylasma',
        'assets': [
          {
            'name': 'Stok-Takip-v0.9.9.apk',
            'browser_download_url':
                'https://github.com/AhmeTalhAkyol/Stok-Takip/releases/download/v0.9.9/Stok-Takip-v0.9.9.apk',
          },
          {
            'name': 'Stok-Takip-v0.9.9-Windows.zip',
            'browser_download_url':
                'https://github.com/AhmeTalhAkyol/Stok-Takip/releases/download/v0.9.9/Stok-Takip-v0.9.9-Windows.zip',
          },
        ],
      },
      {
        'tag_name': 'v0.9.8',
        'name': 'v0.9.8',
        'draft': false,
        'prerelease': true,
        'html_url': 'https://github.com/AhmeTalhAkyol/Stok-Takip/releases/tag/v0.9.8',
        'body': 'Eski surum',
        'assets': [],
      },
    ]);

    final info = UpdateChecker.parseLatestFromReleasesJson(payload, '0.9.8');
    expect(info, isNotNull);
    expect(info!.tagName, 'v0.9.9');
    expect(info.isPrerelease, isTrue);
    expect(info.downloadUrl, endsWith('Stok-Takip-v0.9.9.apk'));
    expect(info.windowsDownloadUrl, endsWith('Stok-Takip-v0.9.9-Windows.zip'));
    expect(info.notes, contains('Rapor paylasma'));

    // Kurulu surum zaten 0.9.9 ise null donmeli
    expect(UpdateChecker.parseLatestFromReleasesJson(payload, '0.9.9'), isNull);
  });

  test('parseLatestFromReleasesJson .exe once listelense bile Windows icin .zip assetini tercih eder',
      () {
    final payload = jsonEncode([
      {
        'tag_name': 'v1.2.2',
        'name': 'Stok Takip v1.2.2',
        'draft': false,
        'prerelease': false,
        'html_url': 'https://github.com/AhmeTalhAkyol/Stok-Takip-Releases/releases/tag/v1.2.2',
        'body': 'Guncelleme',
        'assets': [
          {
            'name': 'Stok-Takip-v1.2.2-Setup.exe',
            'browser_download_url':
                'https://github.com/AhmeTalhAkyol/Stok-Takip-Releases/releases/download/v1.2.2/Stok-Takip-v1.2.2-Setup.exe',
          },
          {
            'name': 'Stok-Takip-v1.2.2-Windows.zip',
            'browser_download_url':
                'https://github.com/AhmeTalhAkyol/Stok-Takip-Releases/releases/download/v1.2.2/Stok-Takip-v1.2.2-Windows.zip',
          },
        ],
      },
    ]);

    final info = UpdateChecker.parseLatestFromReleasesJson(payload, '1.2.1');
    expect(info, isNotNull);
    expect(info!.windowsDownloadUrl, endsWith('Stok-Takip-v1.2.2-Windows.zip'));
  });

  test('dismissed_update_tag app_state tablosunda saklanir ve okunur', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);

    expect(await UpdateChecker.getDismissedTag(db), isNull);
    await UpdateChecker.setDismissedTag(db, 'v0.9.9');
    expect(await UpdateChecker.getDismissedTag(db), 'v0.9.9');
  });

  test('Windows guncelleme PowerShell scripti Turkce yolda tek klasorlu zip paketini uygular',
      () async {
    if (!Platform.isWindows) return;
    final tempRoot = await Directory.systemTemp.createTemp('stok_takip_güncelleme_');
    addTearDown(() async {
      if (tempRoot.existsSync()) await tempRoot.delete(recursive: true);
    });

    final appDir = Directory(p.join(tempRoot.path, 'Uygulama Klasörü'))..createSync();
    final oldDataDir = Directory(p.join(appDir.path, 'data'))..createSync();
    await File(p.join(appDir.path, 'app_version.txt')).writeAsString('v1.2.1');
    await File(p.join(oldDataDir.path, 'asset.txt')).writeAsString('old');

    // Tek üst klasörlü zip hazırla (Stok-Takip-v1.2.2/...)
    final payloadDir = Directory(p.join(tempRoot.path, 'payload', 'Stok-Takip-v1.2.2'))
      ..createSync(recursive: true);
    final payloadDataDir = Directory(p.join(payloadDir.path, 'data'))..createSync();
    await File(p.join(payloadDir.path, 'app_version.txt')).writeAsString('v1.2.2');
    await File(p.join(payloadDataDir.path, 'asset.txt')).writeAsString('new');

    final zipPath = p.join(tempRoot.path, 'Stok-Takip-v1.2.2-Windows.zip');
    final zipRes = await Process.run('powershell.exe', [
      '-NoProfile',
      '-Command',
      "Add-Type -AssemblyName System.IO.Compression.FileSystem; "
          "[System.IO.Compression.ZipFile]::CreateFromDirectory('${p.join(tempRoot.path, 'payload')}', '$zipPath')",
    ]);
    expect(zipRes.exitCode, 0, reason: '${zipRes.stderr}');

    final extractDir = p.join(tempRoot.path, 'extract');
    final scriptPath = p.join(tempRoot.path, 'update.ps1');
    final logPath = p.join(tempRoot.path, 'error.log');
    // Var olmayan exe yolu veriyoruz ki test sırasında gerçek bir pencere açılmasın.
    final fakeExePath = p.join(appDir.path, 'nonexistent_test_app.exe');

    final script = UpdateChecker.buildWindowsUpdateScript(
      parentPid: 999999, // Bekleme hemen geçer
      zipPath: zipPath,
      extractDir: extractDir,
      appDir: appDir.path,
      exePath: fakeExePath,
      logPath: logPath,
    );
    await File(scriptPath).writeAsBytes(<int>[0xEF, 0xBB, 0xBF, ...utf8.encode(script)], flush: true);

    final runRes = await Process.run('powershell.exe', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      scriptPath,
    ]);
    expect(runRes.exitCode, 0, reason: 'stdout=${runRes.stdout}\nstderr=${runRes.stderr}');
    expect(File(logPath).existsSync(), isFalse);
    expect(await File(p.join(appDir.path, 'app_version.txt')).readAsString(), 'v1.2.2');
    expect(await File(p.join(oldDataDir.path, 'asset.txt')).readAsString(), 'new');
    expect(File(zipPath).existsSync(), isFalse);
    expect(Directory(extractDir).existsSync(), isFalse);
  });
}
