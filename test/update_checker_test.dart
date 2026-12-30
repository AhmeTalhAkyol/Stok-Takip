import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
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

  test('dismissed_update_tag app_state tablosunda saklanir ve okunur', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);

    expect(await UpdateChecker.getDismissedTag(db), isNull);
    await UpdateChecker.setDismissedTag(db, 'v0.9.9');
    expect(await UpdateChecker.getDismissedTag(db), 'v0.9.9');
  });
}
