import 'dart:convert';

import '../data/app_database.dart';

/// Gün sonu (iş günü başlangıç saati veya manuel Z-raporu kapatma zamanı) ayarları.
class DayCutoffSettings {
  const DayCutoffSettings({
    this.cutoffHour = 22,
    this.cutoffMinute = 0,
    this.manualPeriodStart,
  });

  /// İş gününün başladığı/bittiği saat (varsayılan 22:00 -> 22:00 sonrası sonraki güne sayılır).
  final int cutoffHour;
  final int cutoffMinute;

  /// Kullanıcı "Şimdi Gün Sonu Kapat" dediyse yeni dönemin başlangıç zamanı.
  final DateTime? manualPeriodStart;

  String get formattedCutoff =>
      '${cutoffHour.toString().padLeft(2, '0')}:${cutoffMinute.toString().padLeft(2, '0')}';

  /// Planlanan kesim saatine göre (manuel kapatma hariç) aktif iş gününün başlangıcı.
  DateTime scheduledDayStart(DateTime now) {
    final scheduledToday = DateTime(now.year, now.month, now.day, cutoffHour, cutoffMinute);
    return now.isBefore(scheduledToday)
        ? scheduledToday.subtract(const Duration(days: 1))
        : scheduledToday;
  }

  /// Aktif "Bugün (Gün Sonu)" başlangıç zamanını hesaplar.
  DateTime currentDayStart(DateTime now) {
    final clockStart = scheduledDayStart(now);
    if (manualPeriodStart != null && manualPeriodStart!.isAfter(clockStart)) {
      return manualPeriodStart!;
    }
    return clockStart;
  }

  /// Aktif "Bugün (Gün Sonu)" bitiş zamanını hesaplar (bir sonraki kesim saati).
  DateTime currentDayEnd(DateTime now) {
    final scheduledToday = DateTime(now.year, now.month, now.day, cutoffHour, cutoffMinute);
    return now.isBefore(scheduledToday)
        ? scheduledToday
        : scheduledToday.add(const Duration(days: 1));
  }

  Map<String, Object?> toJson() => {
        'cutoffHour': cutoffHour,
        'cutoffMinute': cutoffMinute,
        'manualPeriodStart': manualPeriodStart?.toIso8601String(),
      };

  factory DayCutoffSettings.fromJson(Map<String, dynamic> j) => DayCutoffSettings(
        cutoffHour: (j['cutoffHour'] as int?) ?? 22,
        cutoffMinute: (j['cutoffMinute'] as int?) ?? 0,
        manualPeriodStart: j['manualPeriodStart'] == null
            ? null
            : DateTime.tryParse(j['manualPeriodStart'] as String),
      );
}

class DayCutoffStore {
  DayCutoffStore(this._appDb);
  final AppDatabase _appDb;
  static const _key = 'day_cutoff_settings';

  Future<DayCutoffSettings> load() async {
    final rows = await _appDb.db.query('app_state', where: 'key = ?', whereArgs: [_key]);
    if (rows.isEmpty) return const DayCutoffSettings();
    try {
      return DayCutoffSettings.fromJson(
        jsonDecode(rows.first['value'] as String) as Map<String, dynamic>,
      );
    } catch (_) {
      return const DayCutoffSettings();
    }
  }

  Future<void> save(DayCutoffSettings settings) => _appDb.db.rawInsert(
        'INSERT OR REPLACE INTO app_state(key, value) VALUES(?, ?)',
        [_key, jsonEncode(settings.toJson())],
      );
}
