import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../core/receipt_photo_helper.dart';
import '../core/trusted_clock.dart';
import 'app_database.dart';
import 'supabase_auth_service.dart';

class SupabaseConfig {
  /// APK derlenirken `--dart-define=SUPABASE_URL=...` ve `--dart-define=SUPABASE_ANON_KEY=...`
  /// ile gömülen varsayılan bağlantı bilgileri (yeni kurulan telefonlarda otomatik bağlanır).
  static const String defaultUrl = String.fromEnvironment('SUPABASE_URL', defaultValue: '');
  static const String defaultAnonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: '');

  const SupabaseConfig({
    required this.url,
    required this.anonKey,
    this.autoSync = true,
    this.lastSyncedAt,
  });

  final String url;
  final String anonKey;
  final bool autoSync;
  final DateTime? lastSyncedAt;

  bool get isConfigured => url.trim().isNotEmpty && anonKey.trim().isNotEmpty;

  String get normalizedUrl {
    final trimmed = url.trim();
    return trimmed.endsWith('/') ? trimmed.substring(0, trimmed.length - 1) : trimmed;
  }

  SupabaseConfig copyWith({
    String? url,
    String? anonKey,
    bool? autoSync,
    DateTime? lastSyncedAt,
  }) =>
      SupabaseConfig(
        url: url ?? this.url,
        anonKey: anonKey ?? this.anonKey,
        autoSync: autoSync ?? this.autoSync,
        lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      );

  Map<String, Object?> toJson() => {
        'url': url,
        'anonKey': anonKey,
        'autoSync': autoSync,
        'lastSyncedAt': lastSyncedAt?.toIso8601String(),
      };

  factory SupabaseConfig.fromJson(Map<String, dynamic> j) => SupabaseConfig(
        url: (j['url'] as String?) ?? '',
        anonKey: (j['anonKey'] as String?) ?? '',
        autoSync: (j['autoSync'] as bool?) ?? true,
        lastSyncedAt: j['lastSyncedAt'] == null
            ? null
            : DateTime.tryParse(j['lastSyncedAt'] as String),
      );
}

class SyncResult {
  const SyncResult({
    required this.pushedProducts,
    required this.pushedReceipts,
    required this.pushedEntries,
    required this.pulledProducts,
    required this.pulledReceipts,
    required this.pulledEntries,
    this.pushedSales = 0,
    this.pulledSales = 0,
  });

  final int pushedProducts;
  final int pushedReceipts;
  final int pushedEntries;
  final int pulledProducts;
  final int pulledReceipts;
  final int pulledEntries;
  final int pushedSales;
  final int pulledSales;
}

/// Çevrim dışı öncelikli, çoklu cihaz uyumlu Supabase PostgREST senkronizasyon servisi.
///
/// Çakışmasız stok modeli:
/// - `products` gönderilirken `current_stock` gönderilmez; böylece bir cihaz diğerinin
///   stok artışını ezemez.
/// - `receipts` ve `stock_entries` UUID anahtarıyla `ignore-duplicates` olarak gönderilir;
///   Supabase tarafındaki trigger her benzersiz `stock_entries` satırını stoğa tam bir kez ekler.
/// - Ardından güncel `products.current_stock`, `receipts` ve `stock_entries` geri çekilir.
class SupabaseSyncService extends ChangeNotifier {
  SupabaseSyncService(
    this._appDb, {
    http.Client? client,
    this._authService,
  }) : _client = client ?? http.Client();

  final AppDatabase _appDb;
  final http.Client _client;
  final SupabaseAuthService? _authService;
  static const _configKey = 'supabase_sync_config';
  static const _lastPullScopeKey = 'supabase_last_pull_scope';

  bool _syncing = false;
  bool get isSyncing => _syncing;

  DateTime? _lastSyncedAt;
  DateTime? get lastSyncedAt => _lastSyncedAt;

  String? _lastSyncError;
  String? get lastSyncError => _lastSyncError;

  SupabaseConfig? _cachedConfig;
  SupabaseConfig? get cachedConfig => _cachedConfig;

  int _configRevision = 0;
  int get configRevision => _configRevision;

  Future<SupabaseConfig> loadConfig() async {
    final rows = await _appDb.db.query('app_state', where: 'key = ?', whereArgs: [_configKey]);
    if (rows.isEmpty) {
      const cfg = SupabaseConfig(
        url: SupabaseConfig.defaultUrl,
        anonKey: SupabaseConfig.defaultAnonKey,
        autoSync: true,
      );
      _cachedConfig = cfg;
      return cfg;
    }
    try {
      final cfg = SupabaseConfig.fromJson(
        jsonDecode(rows.first['value'] as String) as Map<String, dynamic>,
      );
      if (!cfg.isConfigured && SupabaseConfig.defaultUrl.isNotEmpty) {
        final fallback = SupabaseConfig(
          url: SupabaseConfig.defaultUrl,
          anonKey: SupabaseConfig.defaultAnonKey,
          autoSync: cfg.autoSync,
          lastSyncedAt: cfg.lastSyncedAt,
        );
        _cachedConfig = fallback;
        return fallback;
      }
      _lastSyncedAt = cfg.lastSyncedAt;
      _cachedConfig = cfg;
      return cfg;
    } catch (_) {
      const cfg = SupabaseConfig(
        url: SupabaseConfig.defaultUrl,
        anonKey: SupabaseConfig.defaultAnonKey,
        autoSync: true,
      );
      _cachedConfig = cfg;
      return cfg;
    }
  }

  Future<void> saveConfig(SupabaseConfig config) async {
    await _appDb.db.rawInsert(
      'INSERT OR REPLACE INTO app_state(key, value) VALUES(?, ?)',
      [_configKey, jsonEncode(config.toJson())],
    );
    _lastSyncedAt = config.lastSyncedAt;
    _cachedConfig = config;
    _configRevision++;
    notifyListeners();
  }

  Future<String?> _loadLastPullScope() async {
    final rows = await _appDb.db.query(
      'app_state',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [_lastPullScopeKey],
    );
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<void> _saveLastPullScope(String scope) async {
    await _appDb.db.rawInsert(
      'INSERT OR REPLACE INTO app_state(key, value) VALUES(?, ?)',
      [_lastPullScopeKey, scope],
    );
  }

  Map<String, String> _headers(
    SupabaseConfig config, {
    String? accessToken,
    String? prefer,
    String? range,
  }) =>
      {
        'apikey': config.anonKey.trim(),
        'Authorization': 'Bearer ${(accessToken ?? config.anonKey).trim()}',
        'Content-Type': 'application/json',
        'Prefer': ?prefer,
        if (range != null) ...{
          'Range-Unit': 'items',
          'Range': range,
        },
      };

  Future<String?> _resolveAccessToken(SupabaseConfig config) async {
    final auth = _authService;
    if (auth == null) return null;
    final token = await auth.getValidAccessToken(config);
    if (token == null) {
      throw StateError('Bulut senkronizasyonu için giriş yapmalısınız.');
    }
    return token;
  }

  /// Supabase bağlantısının ve `products` tablosunun erişilebilir olduğunu doğrular.
  Future<void> testConnection(SupabaseConfig config) async {
    if (!config.isConfigured) {
      throw StateError('Supabase URL ve Anon Key girilmelidir.');
    }
    final token = await _resolveAccessToken(config);
    final uri = Uri.parse('${config.normalizedUrl}/rest/v1/products?select=barcode&limit=1');
    final resp = await _client.get(uri, headers: _headers(config, accessToken: token));
    await TrustedClock.syncFromHttpDate(resp.headers['date'], appDb: _appDb);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw StateError('Bağlantı hatası (${resp.statusCode}): ${resp.body}');
    }
  }

  /// Arka plan otomatik senkronizasyonu: yapılandırılmamışsa, kapalıysa, giriş yapılmamışsa
  /// veya internet yoksa sessizce atlanır ve uygulamayı hiç bloklamaz.
  Future<SyncResult?> tryAutoSync() async {
    if (_syncing) return null;
    final config = await loadConfig();
    if (!config.isConfigured || !config.autoSync) return null;
    if (_authService != null && (!_authService.isSignedIn || !_authService.currentRole.isApproved)) {
      return null;
    }
    try {
      return await syncAll(config);
    } catch (e) {
      _lastSyncError = '$e';
      notifyListeners();
      return null;
    }
  }

  /// Aşağı çekerek yenilemede (pull-to-refresh) çağrılır:
  /// Supabase yapılandırılmışsa otomatik senkronize eder, internet yoksa sessizce geçer.
  Future<SyncResult?> trySyncOnRefresh() async {
    if (_syncing) return null;
    final config = await loadConfig();
    if (!config.isConfigured) return null;
    if (_authService != null && (!_authService.isSignedIn || !_authService.currentRole.isApproved)) {
      return null;
    }
    try {
      return await syncAll(config);
    } catch (e) {
      _lastSyncError = '$e';
      notifyListeners();
      return null;
    }
  }

  /// Çift yönlü senkronizasyon: önce yereldeki verileri buluta gönderir,
  /// ardından buluttaki güncel stok/katalog ve fişleri yerel veritabanına birleştirir.
  Future<SyncResult> syncAll(SupabaseConfig config) async {
    if (!config.isConfigured) {
      throw StateError('Supabase URL ve Anon Key ayarlanmamış.');
    }
    if (_syncing) {
      throw StateError('Senkronizasyon zaten devam ediyor.');
    }
    _syncing = true;
    notifyListeners();
    try {
      final token = await _resolveAccessToken(config);
      if (_authService != null) {
        final role = await _authService.refreshMyRole(config);
        if (role != null && !role.isApproved) {
          throw StateError('Hesabınız henüz onaylanmamış.');
        }
      }
      final isAdmin = _authService == null || _authService.currentRole.isAdminOrAbove;
      final pushed = await _push(config, accessToken: token, isAdmin: isAdmin);
      final pulled = await _pull(config, accessToken: token, isAdmin: isAdmin);
      final now = TrustedClock.now();
      _lastSyncError = null;
      await saveConfig(config.copyWith(lastSyncedAt: now));
      return SyncResult(
        pushedProducts: pushed.$1,
        pushedReceipts: pushed.$2,
        pushedEntries: pushed.$3,
        pulledProducts: pulled.$1,
        pulledReceipts: pulled.$2,
        pulledEntries: pulled.$3,
        pushedSales: pushed.$4,
        pulledSales: pulled.$4,
      );
    } catch (e) {
      _lastSyncError = '$e';
      rethrow;
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// Yalnızca buluttaki ürün/fiş verilerini yerel veritabanına çeker.
  Future<SyncResult> pullOnly(SupabaseConfig config) async {
    if (!config.isConfigured) {
      throw StateError('Supabase URL ve Anon Key ayarlanmamış.');
    }
    if (_syncing) {
      throw StateError('Senkronizasyon zaten devam ediyor.');
    }
    _syncing = true;
    notifyListeners();
    try {
      final token = await _resolveAccessToken(config);
      if (_authService != null) {
        final role = await _authService.refreshMyRole(config);
        if (role != null && !role.isApproved) {
          throw StateError('Hesabınız henüz onaylanmamış.');
        }
      }
      final isAdmin = _authService == null || _authService.currentRole.isAdminOrAbove;
      final pulled = await _pull(config, accessToken: token, isAdmin: isAdmin);
      final now = TrustedClock.now();
      await saveConfig(config.copyWith(lastSyncedAt: now));
      return SyncResult(
        pushedProducts: 0,
        pushedReceipts: 0,
        pushedEntries: 0,
        pulledProducts: pulled.$1,
        pulledReceipts: pulled.$2,
        pulledEntries: pulled.$3,
        pushedSales: 0,
        pulledSales: pulled.$4,
      );
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// Fiş/satış/düzeltme hareketleriyle açıklanamayan yerel açılış stoklarını
  /// (ör. senkronizasyon öncesi veya eski içe aktarmalardan kalan stoklar)
  /// tek seferlik `stock_adjustments` satırına dönüştürür; böylece bulut sync'te kaybolmaz.
  ///
  /// ÖNEMLİ: Kasiyer pull'ı `stock_entries` / `stock_adjustments` çekmediği için
  /// son pull kapsamı `'cashier'` ise veya ürün buluttan temiz çekildiyse
  /// (`is_dirty = 0 AND updated_at IS NOT NULL`) sahte açılış stoğu üretilmez.
  Future<void> _reconcileOrphanLocalStock() async {
    if (await _loadLastPullScope() == 'cashier') {
      return;
    }
    final rows = await _appDb.db.rawQuery('''
      SELECT
        p.barcode,
        p.current_stock,
        COALESCE((SELECT SUM(se.quantity) FROM stock_entries se JOIN receipts r ON r.id = se.receipt_id WHERE se.barcode = p.barcode AND COALESCE(r.is_deleted, 0) = 0), 0) AS in_qty,
        COALESCE((SELECT SUM(si.quantity - COALESCE(si.returned_quantity, 0)) FROM sale_items si JOIN sales s ON s.id = si.sale_id WHERE si.barcode = p.barcode AND COALESCE(s.is_cancelled, 0) = 0), 0) AS out_qty,
        COALESCE((SELECT SUM(sa.delta) FROM stock_adjustments sa WHERE sa.barcode = p.barcode), 0) AS adj_qty
      FROM products p
      WHERE p.is_dirty = 1 OR p.updated_at IS NULL
    ''');
    const uuid = Uuid();
    final nowIso = TrustedClock.now().toIso8601String();
    await _appDb.db.transaction((txn) async {
      for (final r in rows) {
        final current = (r['current_stock'] as num).toInt();
        final ledger = (r['in_qty'] as num).toInt() -
            (r['out_qty'] as num).toInt() +
            (r['adj_qty'] as num).toInt();
        final diff = current - ledger;
        if (diff != 0) {
          await txn.insert('stock_adjustments', {
            'id': uuid.v4(),
            'barcode': r['barcode'] as String,
            'delta': diff,
            'reason': 'opening',
            'created_at': nowIso,
          });
        }
      }
    });
  }

  Future<(int, int, int, int)> _push(
    SupabaseConfig config, {
    String? accessToken,
    required bool isAdmin,
  }) async {
    if (isAdmin) {
      await _reconcileOrphanLocalStock();
    }
    // Çoklu cihaz çakışma koruması: yalnızca yerelde yeni eklenen veya düzenlenen
    // (is_dirty = 1 veya henüz sync edilmemiş updated_at IS NULL) ürünleri gönder.
    final products = isAdmin
        ? await _appDb.db.query(
            'products',
            where: 'is_dirty = 1 OR updated_at IS NULL',
          )
        : const <Map<String, Object?>>[];
    final receipts = isAdmin ? await _appDb.db.query('receipts') : const <Map<String, Object?>>[];
    final entries =
        isAdmin ? await _appDb.db.query('stock_entries') : const <Map<String, Object?>>[];
    final sales = await _appDb.db.query('sales');
    final saleItems = await _appDb.db.query('sale_items');
    final adjustments =
        isAdmin ? await _appDb.db.query('stock_adjustments') : const <Map<String, Object?>>[];
    final expenses = isAdmin ? await _appDb.db.query('expenses') : const <Map<String, Object?>>[];

    if (products.isNotEmpty) {
      // ÖNEMLİ: `current_stock` gönderilmez; bulutta stok yalnızca trigger + stock_entries
      // ile hesaplanır. Böylece birden fazla cihaz birbirinin stoğunu ezmez.
      final nowUtc = TrustedClock.now().toUtc().toIso8601String();
      final body = [
        for (final p in products)
          {
            'barcode': p['barcode'],
            'name': p['name'],
            'selling_price_kurus': p['selling_price_kurus'],
            'purchase_price_kurus': (p['purchase_price_kurus'] as int?) ?? 0,
            'pack_size': (p['pack_size'] as int?) != null && (p['pack_size'] as int) > 0
                ? p['pack_size']
                : null,
            'vat_rate': (p['vat_rate'] as int?) ?? 1,
            'is_weighted': ((p['is_weighted'] as int?) ?? 0) == 1,
            'is_active': (p['is_active'] as int) == 1,
            'updated_at': (p['updated_at'] as String?) ?? nowUtc,
          },
      ];
      await _postRows(
        config,
        'products',
        'barcode',
        body,
        resolution: 'merge-duplicates',
        accessToken: accessToken,
      );
      await _appDb.db.transaction((txn) async {
        for (final p in products) {
          await txn.update(
            'products',
            {'is_dirty': 0, 'updated_at': (p['updated_at'] as String?) ?? nowUtc},
            where: 'barcode = ?',
            whereArgs: [p['barcode']],
          );
        }
      });
    }

    if (receipts.isNotEmpty) {
      // Yerel fotoğrafı olup henüz buluta yüklenmemiş fiş/faturaları Supabase Storage'a yükle.
      final uploadedUrls = <String, String>{};
      for (final r in receipts) {
        final id = r['id'] as String;
        final localPath = r['photo_local_path'] as String?;
        final existingUrl = r['photo_url'] as String?;
        if (localPath != null &&
            localPath.isNotEmpty &&
            (existingUrl == null || existingUrl.isEmpty)) {
          final file = File(localPath);
          if (file.existsSync()) {
            final url = await _uploadReceiptPhoto(config, id, file, accessToken: accessToken);
            if (url != null) {
              uploadedUrls[id] = url;
              await _appDb.db.update(
                'receipts',
                {'photo_url': url, 'is_dirty': 1},
                where: 'id = ?',
                whereArgs: [id],
              );
            }
          }
        }
      }

      final cleanReceipts = [
        for (final r in receipts)
          if (((r['is_dirty'] as int?) ?? 0) == 0 && !uploadedUrls.containsKey(r['id'])) r
      ];
      final dirtyReceipts = [
        for (final r in receipts)
          if (((r['is_dirty'] as int?) ?? 0) == 1 || uploadedUrls.containsKey(r['id'])) r
      ];
      Map<String, Object?> mapReceipt(Map<String, Object?> r) {
        final id = r['id'] as String;
        return {
          'id': id,
          'supplier_name': r['supplier_name'],
          'receipt_no': r['receipt_no'],
          'receipt_date': DateTime.parse(r['receipt_date'] as String).toUtc().toIso8601String(),
          'total_amount_kurus': r['total_amount_kurus'],
          'doc_type': (r['doc_type'] as String?) ?? 'receipt',
          'photo_url': uploadedUrls[id] ?? r['photo_url'],
          'is_deleted': ((r['is_deleted'] as int?) ?? 0) == 1,
        };
      }
      if (cleanReceipts.isNotEmpty) {
        await _postRows(
          config,
          'receipts',
          'id',
          [for (final r in cleanReceipts) mapReceipt(r)],
          resolution: 'ignore-duplicates',
          accessToken: accessToken,
        );
      }
      if (dirtyReceipts.isNotEmpty) {
        await _postRows(
          config,
          'receipts',
          'id',
          [for (final r in dirtyReceipts) mapReceipt(r)],
          resolution: 'merge-duplicates',
          accessToken: accessToken,
        );
        await _appDb.db.transaction((txn) async {
          for (final r in dirtyReceipts) {
            await txn.update('receipts', {'is_dirty': 0}, where: 'id = ?', whereArgs: [r['id']]);
          }
        });
      }
    }

    if (entries.isNotEmpty) {
      final cleanEntries = [for (final e in entries) if (((e['is_dirty'] as int?) ?? 0) == 0) e];
      final dirtyEntries = [for (final e in entries) if (((e['is_dirty'] as int?) ?? 0) == 1) e];
      Map<String, Object?> mapEntry(Map<String, Object?> e) => {
            'id': e['id'],
            'receipt_id': e['receipt_id'],
            'barcode': e['barcode'],
            'quantity': e['quantity'],
            'unit_purchase_price_kurus': e['unit_purchase_price_kurus'],
            'vat_rate': (e['vat_rate'] as int?) ?? 1,
            'expiry_date': e['expiry_date'],
          };
      if (cleanEntries.isNotEmpty) {
        await _postRows(
          config,
          'stock_entries',
          'id',
          [for (final e in cleanEntries) mapEntry(e)],
          resolution: 'ignore-duplicates',
          accessToken: accessToken,
        );
      }
      if (dirtyEntries.isNotEmpty) {
        await _postRows(
          config,
          'stock_entries',
          'id',
          [for (final e in dirtyEntries) mapEntry(e)],
          resolution: 'merge-duplicates',
          accessToken: accessToken,
        );
        await _appDb.db.transaction((txn) async {
          for (final e in dirtyEntries) {
            await txn.update(
              'stock_entries',
              {'is_dirty': 0},
              where: 'id = ?',
              whereArgs: [e['id']],
            );
          }
        });
      }
    }

    if (sales.isNotEmpty) {
      final cleanSales = [for (final s in sales) if (((s['is_dirty'] as int?) ?? 0) == 0) s];
      final dirtySales = [for (final s in sales) if (((s['is_dirty'] as int?) ?? 0) == 1) s];
      Map<String, Object?> mapSale(Map<String, Object?> s) => {
            'id': s['id'],
            'sale_date': DateTime.parse(s['sale_date'] as String).toUtc().toIso8601String(),
            'payment_method': s['payment_method'],
            'subtotal_kurus': s['subtotal_kurus'],
            'final_total_kurus': s['final_total_kurus'],
            'price_adjustment_kurus': s['price_adjustment_kurus'],
            'is_cancelled': ((s['is_cancelled'] as int?) ?? 0) == 1,
            'cancelled_at': s['cancelled_at'] == null
                ? null
                : DateTime.parse(s['cancelled_at'] as String).toUtc().toIso8601String(),
          };
      if (cleanSales.isNotEmpty) {
        await _postRows(
          config,
          'sales',
          'id',
          [for (final s in cleanSales) mapSale(s)],
          resolution: 'ignore-duplicates',
          accessToken: accessToken,
        );
      }
      if (dirtySales.isNotEmpty) {
        await _postRows(
          config,
          'sales',
          'id',
          [for (final s in dirtySales) mapSale(s)],
          resolution: 'merge-duplicates',
          accessToken: accessToken,
        );
        await _appDb.db.transaction((txn) async {
          for (final s in dirtySales) {
            await txn.update('sales', {'is_dirty': 0}, where: 'id = ?', whereArgs: [s['id']]);
          }
        });
      }
    }

    if (saleItems.isNotEmpty) {
      final cleanItems = [for (final si in saleItems) if (((si['is_dirty'] as int?) ?? 0) == 0) si];
      final dirtyItems = [for (final si in saleItems) if (((si['is_dirty'] as int?) ?? 0) == 1) si];
      Map<String, Object?> mapSaleItem(Map<String, Object?> si) => {
            'id': si['id'],
            'sale_id': si['sale_id'],
            'barcode': si['barcode'],
            'quantity': si['quantity'],
            'is_weighted': ((si['is_weighted'] as int?) ?? 0) == 1,
            'unit_price_kurus': si['unit_price_kurus'],
            'line_total_kurus': si['line_total_kurus'],
            'vat_rate': (si['vat_rate'] as int?) ?? 1,
            'vat_kurus': (si['vat_kurus'] as int?) ?? 0,
            'returned_quantity': (si['returned_quantity'] as int?) ?? 0,
          };
      if (cleanItems.isNotEmpty) {
        await _postRows(
          config,
          'sale_items',
          'id',
          [for (final si in cleanItems) mapSaleItem(si)],
          resolution: 'ignore-duplicates',
          accessToken: accessToken,
        );
      }
      if (dirtyItems.isNotEmpty) {
        await _postRows(
          config,
          'sale_items',
          'id',
          [for (final si in dirtyItems) mapSaleItem(si)],
          resolution: 'merge-duplicates',
          accessToken: accessToken,
        );
        await _appDb.db.transaction((txn) async {
          for (final si in dirtyItems) {
            await txn.update(
              'sale_items',
              {'is_dirty': 0},
              where: 'id = ?',
              whereArgs: [si['id']],
            );
          }
        });
      }
    }

    if (adjustments.isNotEmpty) {
      final body = [
        for (final a in adjustments)
          {
            'id': a['id'],
            'barcode': a['barcode'],
            'delta': a['delta'],
            'reason': a['reason'] ?? 'opening',
            'created_at': DateTime.parse(a['created_at'] as String).toUtc().toIso8601String(),
          },
      ];
      await _postRows(
        config,
        'stock_adjustments',
        'id',
        body,
        resolution: 'merge-duplicates',
        accessToken: accessToken,
      );
    }

    if (expenses.isNotEmpty) {
      final cleanExpenses = [for (final ex in expenses) if (((ex['is_dirty'] as int?) ?? 0) == 0) ex];
      final dirtyExpenses = [for (final ex in expenses) if (((ex['is_dirty'] as int?) ?? 0) == 1) ex];
      Map<String, Object?> mapExpense(Map<String, Object?> ex) => {
            'id': ex['id'],
            'expense_date': DateTime.parse(ex['expense_date'] as String).toUtc().toIso8601String(),
            'category': ex['category'],
            'amount_kurus': ex['amount_kurus'],
            'payment_method': (ex['payment_method'] as String?) ?? 'cash',
            'note': ex['note'],
            'is_deleted': ((ex['is_deleted'] as int?) ?? 0) == 1,
          };
      try {
        if (cleanExpenses.isNotEmpty) {
          await _postRows(
            config,
            'expenses',
            'id',
            [for (final ex in cleanExpenses) mapExpense(ex)],
            resolution: 'ignore-duplicates',
            accessToken: accessToken,
          );
        }
        if (dirtyExpenses.isNotEmpty) {
          await _postRows(
            config,
            'expenses',
            'id',
            [for (final ex in dirtyExpenses) mapExpense(ex)],
            resolution: 'merge-duplicates',
            accessToken: accessToken,
          );
          await _appDb.db.transaction((txn) async {
            for (final ex in dirtyExpenses) {
              await txn.update(
                'expenses',
                {'is_dirty': 0},
                where: 'id = ?',
                whereArgs: [ex['id']],
              );
            }
          });
        }
      } on _SupabaseHttpException catch (e) {
        final missingTable = e.statusCode == 404 ||
            e.body.contains('PGRST205') ||
            e.body.contains('42P01');
        if (!missingTable) rethrow;
      }
    }

    return (products.length, receipts.length, entries.length, sales.length);
  }

  static const int _pushBatchSize = 500;
  static const int _pullPageSize = 1000;
  static const int _maxPullPages = 200; // en fazla 200.000 satır/tablo (sonsuz döngü koruması)

  Future<void> _postRows(
    SupabaseConfig config,
    String table,
    String conflictColumn,
    List<Map<String, Object?>> rows, {
    required String resolution,
    String? accessToken,
  }) async {
    final uri = Uri.parse('${config.normalizedUrl}/rest/v1/$table?on_conflict=$conflictColumn');
    for (var offset = 0; offset < rows.length; offset += _pushBatchSize) {
      final end = (offset + _pushBatchSize < rows.length) ? offset + _pushBatchSize : rows.length;
      final batch = rows.sublist(offset, end);
      final resp = await _client.post(
        uri,
        headers: _headers(
          config,
          accessToken: accessToken,
          prefer: 'resolution=$resolution,return=minimal',
        ),
        body: jsonEncode(batch),
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw _SupabaseHttpException(
          resp.statusCode,
          resp.body,
          prefix: '$table gönderilemedi',
        );
      }
    }
  }

  Future<(int, int, int, int)> _pull(
    SupabaseConfig config, {
    String? accessToken,
    required bool isAdmin,
  }) async {
    final products = await _fetchTable(
      config,
      'products?select=barcode,name,selling_price_kurus,purchase_price_kurus,current_stock,pack_size,vat_rate,is_weighted,is_active,updated_at&order=barcode.asc',
      accessToken: accessToken,
    );
    final receipts = isAdmin
        ? await _fetchTable(
            config,
            'receipts?select=id,supplier_name,receipt_no,receipt_date,total_amount_kurus,doc_type,photo_url,is_deleted&order=id.asc',
            accessToken: accessToken,
          )
        : const <Map<String, dynamic>>[];
    final entries = isAdmin
        ? await _fetchTable(
            config,
            'stock_entries?select=id,receipt_id,barcode,quantity,unit_purchase_price_kurus,vat_rate,expiry_date&order=id.asc',
            accessToken: accessToken,
          )
        : const <Map<String, dynamic>>[];
    final sales = await _fetchTableOptional(
      config,
      'sales?select=id,sale_date,payment_method,subtotal_kurus,final_total_kurus,price_adjustment_kurus,is_cancelled,cancelled_at&order=id.asc',
      accessToken: accessToken,
    );
    final saleItems = await _fetchTableOptional(
      config,
      'sale_items?select=id,sale_id,barcode,quantity,is_weighted,unit_price_kurus,line_total_kurus,vat_rate,vat_kurus,returned_quantity&order=id.asc',
      accessToken: accessToken,
    );
    final adjustments = isAdmin
        ? await _fetchTableOptional(
            config,
            'stock_adjustments?select=id,barcode,delta,reason,created_at&order=id.asc',
            accessToken: accessToken,
          )
        : const <Map<String, dynamic>>[];
    final expenses = isAdmin
        ? await _fetchTableOptional(
            config,
            'expenses?select=id,expense_date,category,amount_kurus,payment_method,note,is_deleted&order=id.asc',
            accessToken: accessToken,
          )
        : const <Map<String, dynamic>>[];

    await _appDb.db.transaction((txn) async {
      // Yerelde henüz push edilmemiş (is_dirty = 1) ürünlerin barkodlarını koru.
      final dirtyProductRows = await txn.query(
        'products',
        columns: ['barcode'],
        where: 'is_dirty = 1',
      );
      final dirtyBarcodes = {for (final r in dirtyProductRows) r['barcode'] as String};
      final fallbackUtc = TrustedClock.now().toUtc().toIso8601String();

      for (final p in products) {
        final barcode = p['barcode'] as String;
        final remoteStock = (p['current_stock'] as num).toInt();
        if (dirtyBarcodes.contains(barcode)) {
          // Yerel düzenleme henüz gönderilmemiş; yalnızca bulut stoğunu güncelle.
          await txn.update(
            'products',
            {'current_stock': remoteStock},
            where: 'barcode = ?',
            whereArgs: [barcode],
          );
          continue;
        }
        final isActiveRaw = p['is_active'];
        final isActiveInt =
            isActiveRaw is bool ? (isActiveRaw ? 1 : 0) : (isActiveRaw as int? ?? 1);
        final isWeightedRaw = p['is_weighted'];
        final isWeightedInt =
            isWeightedRaw is bool ? (isWeightedRaw ? 1 : 0) : (isWeightedRaw as int? ?? 0);
        await txn.rawInsert(
          '''
          INSERT INTO products (
            barcode, name, selling_price_kurus, purchase_price_kurus,
            current_stock, pack_size, vat_rate, is_weighted, is_active, updated_at, is_dirty
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
          ON CONFLICT(barcode) DO UPDATE SET
            name = excluded.name,
            selling_price_kurus = excluded.selling_price_kurus,
            purchase_price_kurus = excluded.purchase_price_kurus,
            current_stock = excluded.current_stock,
            pack_size = excluded.pack_size,
            vat_rate = excluded.vat_rate,
            is_weighted = excluded.is_weighted,
            is_active = excluded.is_active,
            updated_at = excluded.updated_at,
            is_dirty = 0
          ''',
          [
            barcode,
            p['name'] as String,
            (p['selling_price_kurus'] as num).toInt(),
            (p['purchase_price_kurus'] as num?)?.toInt() ?? 0,
            remoteStock,
            (p['pack_size'] as num?)?.toInt(),
            (p['vat_rate'] as num?)?.toInt() ?? 1,
            isWeightedInt,
            isActiveInt,
            (p['updated_at'] as String?) ?? fallbackUtc,
          ],
        );
      }

      final dirtyReceiptRows = await txn.query('receipts', columns: ['id'], where: 'is_dirty = 1');
      final dirtyReceiptIds = {for (final r in dirtyReceiptRows) r['id'] as String};
      final localPhotoRows = await txn.query(
        'receipts',
        columns: ['id', 'photo_local_path'],
        where: 'photo_local_path IS NOT NULL',
      );
      final localPhotos = {
        for (final r in localPhotoRows) r['id'] as String: r['photo_local_path'] as String?,
      };
      for (final r in receipts) {
        final id = r['id'] as String;
        if (dirtyReceiptIds.contains(id)) continue;
        final isDelRaw = r['is_deleted'];
        final isDelInt = isDelRaw is bool ? (isDelRaw ? 1 : 0) : (isDelRaw as int? ?? 0);
        await txn.rawInsert(
          '''
          INSERT INTO receipts (
            id, supplier_name, receipt_no, receipt_date,
            total_amount_kurus, doc_type, photo_local_path, photo_url, is_deleted, is_dirty
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
          ON CONFLICT(id) DO UPDATE SET
            supplier_name = excluded.supplier_name,
            receipt_no = excluded.receipt_no,
            receipt_date = excluded.receipt_date,
            total_amount_kurus = excluded.total_amount_kurus,
            doc_type = excluded.doc_type,
            photo_local_path = excluded.photo_local_path,
            photo_url = excluded.photo_url,
            is_deleted = excluded.is_deleted,
            is_dirty = 0
          ''',
          [
            id,
            r['supplier_name'] as String,
            r['receipt_no'] as String?,
            DateTime.parse(r['receipt_date'] as String).toLocal().toIso8601String(),
            (r['total_amount_kurus'] as num).toInt(),
            (r['doc_type'] as String?) ?? 'receipt',
            localPhotos[id],
            r['photo_url'] as String?,
            isDelInt,
          ],
        );
      }

      final dirtyEntryRows =
          await txn.query('stock_entries', columns: ['id'], where: 'is_dirty = 1');
      final dirtyEntryIds = {for (final e in dirtyEntryRows) e['id'] as String};
      for (final e in entries) {
        final id = e['id'] as String;
        if (dirtyEntryIds.contains(id)) continue;
        await txn.rawInsert(
          '''
          INSERT INTO stock_entries (
            id, receipt_id, barcode, quantity,
            unit_purchase_price_kurus, vat_rate, expiry_date, is_dirty
          ) VALUES (?, ?, ?, ?, ?, ?, ?, 0)
          ON CONFLICT(id) DO UPDATE SET
            receipt_id = excluded.receipt_id,
            barcode = excluded.barcode,
            quantity = excluded.quantity,
            unit_purchase_price_kurus = excluded.unit_purchase_price_kurus,
            vat_rate = excluded.vat_rate,
            expiry_date = excluded.expiry_date,
            is_dirty = 0
          ''',
          [
            id,
            e['receipt_id'] as String,
            e['barcode'] as String,
            (e['quantity'] as num).toInt(),
            (e['unit_purchase_price_kurus'] as num).toInt(),
            (e['vat_rate'] as num?)?.toInt() ?? 1,
            e['expiry_date'] as String?,
          ],
        );
      }

      final dirtySaleRows = await txn.query('sales', columns: ['id'], where: 'is_dirty = 1');
      final dirtySaleIds = {for (final s in dirtySaleRows) s['id'] as String};
      for (final s in sales) {
        final id = s['id'] as String;
        if (dirtySaleIds.contains(id)) continue;
        final isCancelledRaw = s['is_cancelled'];
        final isCancelledInt = isCancelledRaw is bool
            ? (isCancelledRaw ? 1 : 0)
            : (isCancelledRaw as int? ?? 0);
        await txn.rawInsert(
          '''
          INSERT INTO sales (
            id, sale_date, payment_method, subtotal_kurus,
            final_total_kurus, price_adjustment_kurus, is_cancelled, cancelled_at, is_dirty
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)
          ON CONFLICT(id) DO UPDATE SET
            sale_date = excluded.sale_date,
            payment_method = excluded.payment_method,
            subtotal_kurus = excluded.subtotal_kurus,
            final_total_kurus = excluded.final_total_kurus,
            price_adjustment_kurus = excluded.price_adjustment_kurus,
            is_cancelled = excluded.is_cancelled,
            cancelled_at = excluded.cancelled_at,
            is_dirty = 0
          ''',
          [
            id,
            DateTime.parse(s['sale_date'] as String).toLocal().toIso8601String(),
            s['payment_method'] as String,
            (s['subtotal_kurus'] as num).toInt(),
            (s['final_total_kurus'] as num).toInt(),
            (s['price_adjustment_kurus'] as num).toInt(),
            isCancelledInt,
            s['cancelled_at'] == null
                ? null
                : DateTime.parse(s['cancelled_at'] as String).toLocal().toIso8601String(),
          ],
        );
      }

      final dirtySaleItemRows =
          await txn.query('sale_items', columns: ['id'], where: 'is_dirty = 1');
      final dirtySaleItemIds = {for (final si in dirtySaleItemRows) si['id'] as String};
      for (final si in saleItems) {
        final id = si['id'] as String;
        if (dirtySaleItemIds.contains(id)) continue;
        final isWeightedRaw = si['is_weighted'];
        final isWeightedInt =
            isWeightedRaw is bool ? (isWeightedRaw ? 1 : 0) : (isWeightedRaw as int? ?? 0);
        await txn.rawInsert(
          '''
          INSERT INTO sale_items (
            id, sale_id, barcode, quantity, is_weighted,
            unit_price_kurus, line_total_kurus, vat_rate, vat_kurus, returned_quantity, is_dirty
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
          ON CONFLICT(id) DO UPDATE SET
            sale_id = excluded.sale_id,
            barcode = excluded.barcode,
            quantity = excluded.quantity,
            is_weighted = excluded.is_weighted,
            unit_price_kurus = excluded.unit_price_kurus,
            line_total_kurus = excluded.line_total_kurus,
            vat_rate = excluded.vat_rate,
            vat_kurus = excluded.vat_kurus,
            returned_quantity = excluded.returned_quantity,
            is_dirty = 0
          ''',
          [
            id,
            si['sale_id'] as String,
            si['barcode'] as String,
            (si['quantity'] as num).toInt(),
            isWeightedInt,
            (si['unit_price_kurus'] as num).toInt(),
            (si['line_total_kurus'] as num).toInt(),
            (si['vat_rate'] as num?)?.toInt() ?? 1,
            (si['vat_kurus'] as num?)?.toInt() ?? 0,
            (si['returned_quantity'] as num?)?.toInt() ?? 0,
          ],
        );
      }

      for (final a in adjustments) {
        await txn.insert(
          'stock_adjustments',
          {
            'id': a['id'] as String,
            'barcode': a['barcode'] as String,
            'delta': (a['delta'] as num).toInt(),
            'reason': (a['reason'] as String?) ?? 'opening',
            'created_at': DateTime.parse(a['created_at'] as String).toLocal().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      final dirtyExpenseRows =
          await txn.query('expenses', columns: ['id'], where: 'is_dirty = 1');
      final dirtyExpenseIds = {for (final ex in dirtyExpenseRows) ex['id'] as String};
      for (final ex in expenses) {
        final id = ex['id'] as String;
        if (dirtyExpenseIds.contains(id)) continue;
        final isDelRaw = ex['is_deleted'];
        final isDelInt = isDelRaw is bool ? (isDelRaw ? 1 : 0) : (isDelRaw as int? ?? 0);
        await txn.rawInsert(
          '''
          INSERT INTO expenses (
            id, expense_date, category, amount_kurus, payment_method, note, is_deleted, is_dirty
          ) VALUES (?, ?, ?, ?, ?, ?, ?, 0)
          ON CONFLICT(id) DO UPDATE SET
            expense_date = excluded.expense_date,
            category = excluded.category,
            amount_kurus = excluded.amount_kurus,
            payment_method = excluded.payment_method,
            note = excluded.note,
            is_deleted = excluded.is_deleted,
            is_dirty = 0
          ''',
          [
            id,
            DateTime.parse(ex['expense_date'] as String).toLocal().toIso8601String(),
            ex['category'] as String,
            (ex['amount_kurus'] as num).toInt(),
            (ex['payment_method'] as String?) ?? 'cash',
            ex['note'] as String?,
            isDelInt,
          ],
        );
      }

      // Buluttan silinen ürünleri yerelden temizle (yalnızca buluttan ürün listesi geldiyse
      // ve ürün yerelde yeni eklenmemiş / düzenlenmemişse).
      if (products.isNotEmpty) {
        final remoteBarcodes = {for (final p in products) p['barcode'] as String};
        final localCleanRows = await txn.query(
          'products',
          columns: ['barcode'],
          where: 'is_dirty = 0',
        );
        for (final row in localCleanRows) {
          final localBarcode = row['barcode'] as String;
          if (remoteBarcodes.contains(localBarcode)) continue;
          final hasEntries = (await txn.rawQuery(
                'SELECT 1 FROM stock_entries WHERE barcode = ? LIMIT 1',
                [localBarcode],
              ))
              .isNotEmpty;
          final hasSales = !hasEntries &&
              (await txn.rawQuery(
                'SELECT 1 FROM sale_items WHERE barcode = ? LIMIT 1',
                [localBarcode],
              ))
                  .isNotEmpty;
          final hasAdj = !hasEntries &&
              !hasSales &&
              (await txn.rawQuery(
                'SELECT 1 FROM stock_adjustments WHERE barcode = ? LIMIT 1',
                [localBarcode],
              ))
                  .isNotEmpty;
          if (!hasEntries && !hasSales && !hasAdj) {
            await txn.delete('products', where: 'barcode = ?', whereArgs: [localBarcode]);
          } else {
            await txn.update(
              'products',
              {'is_active': 0, 'is_dirty': 0},
              where: 'barcode = ?',
              whereArgs: [localBarcode],
            );
          }
        }
      }
    });

    await _saveLastPullScope(isAdmin ? 'admin' : 'cashier');

    return (products.length, receipts.length, entries.length, sales.length);
  }

  Future<List<Map<String, dynamic>>> _fetchTableOptional(
    SupabaseConfig config,
    String query, {
    String? accessToken,
  }) async {
    try {
      return await _fetchTable(config, query, accessToken: accessToken);
    } on _SupabaseHttpException catch (e) {
      // Yalnızca eski şemada tablo henüz oluşturulmamışsa (404 / PGRST205 / 42P01) boş dön.
      // Geçici ağ veya sunucu hataları yutulmamalı; aksi halde eksik pull sonrası
      // _reconcileOrphanLocalStock sahte açılış stoğu üretebilir.
      final missingTable = e.statusCode == 404 ||
          e.body.contains('PGRST205') ||
          e.body.contains('42P01');
      if (missingTable) return const [];
      rethrow;
    }
  }

  /// PostgREST'in varsayılan 1000 satır sınırını aşmak için `Range` başlığıyla
  /// sayfa sayfa tüm kayıtları çeker.
  Future<List<Map<String, dynamic>>> _fetchTable(
    SupabaseConfig config,
    String query, {
    String? accessToken,
  }) async {
    final uri = Uri.parse('${config.normalizedUrl}/rest/v1/$query');
    final all = <Map<String, dynamic>>[];

    for (var page = 0; page < _maxPullPages; page++) {
      final from = page * _pullPageSize;
      final to = from + _pullPageSize - 1;
      final resp = await _client.get(
        uri,
        headers: _headers(config, accessToken: accessToken, range: '$from-$to'),
      );
      if (page == 0) {
        await TrustedClock.syncFromHttpDate(resp.headers['date'], appDb: _appDb);
      }
      // Tam 1000'in katı satır varsa bir sonraki sayfada PostgREST 416 döner -> normal bitiş.
      if (resp.statusCode == 416) break;
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw _SupabaseHttpException(resp.statusCode, resp.body);
      }
      final decoded = jsonDecode(resp.body);
      if (decoded is! List) break;
      final chunk = decoded.cast<Map<String, dynamic>>();
      all.addAll(chunk);
      if (chunk.length < _pullPageSize) break;
    }

    return all;
  }

  /// Fiş/fatura fotoğrafını Supabase Storage (`receipt-photos` bucket) üzerine yükler.
  /// Başarılı olursa herkese açık okuma URL'sini (önbellek kırıcı sürüm parametresiyle),
  /// hata olursa `null` döndürür (senkronu bozmaz).
  Future<String?> _uploadReceiptPhoto(
    SupabaseConfig config,
    String receiptId,
    File file, {
    String? accessToken,
  }) async {
    try {
      final bytes = await file.readAsBytes();
      final format = detectImageFormat(bytes);
      final objectPath = '$receiptId.${format.extension}';
      final uri = Uri.parse('${config.normalizedUrl}/storage/v1/object/receipt-photos/$objectPath');
      final resp = await _client.post(
        uri,
        headers: {
          'apikey': config.anonKey.trim(),
          'Authorization': 'Bearer ${(accessToken ?? config.anonKey).trim()}',
          'Content-Type': format.mimeType,
          'x-upsert': 'true',
        },
        body: bytes,
      );
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final v = TrustedClock.now().millisecondsSinceEpoch;
        return '${config.normalizedUrl}/storage/v1/object/public/receipt-photos/$objectPath?v=$v';
      }
    } catch (_) {}
    return null;
  }
}

class _SupabaseHttpException implements Exception {
  const _SupabaseHttpException(
    this.statusCode,
    this.body, {
    this.prefix = 'Veri çekilemedi',
  });
  final int statusCode;
  final String body;
  final String prefix;

  @override
  String toString() => '$prefix ($statusCode): $body';
}
