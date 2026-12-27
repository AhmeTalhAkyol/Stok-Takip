import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';
import '../data/supabase_sync_service.dart';

enum UserRole { cashier, admin }

/// Mevcut widget ağacında kullanıcının Admin olup olmadığını döndürür.
/// İzole widget testlerinde [RoleController] sağlanmadıysa `true` döner.
bool isAdminRole(BuildContext context, {bool listen = true}) {
  try {
    return listen
        ? context.watch<RoleController>().isAdmin
        : context.read<RoleController>().isAdmin;
  } catch (_) {
    return true;
  }
}

/// Uygulama içi Kasiyer / Admin rol yönetimi ve Admin PIN doğrulaması.
/// Varsayılan rol her zaman [UserRole.cashier]'dır.
class RoleController extends ChangeNotifier {
  RoleController(this._appDb);

  static const String roleKey = 'user_role';
  static const String pinHashKey = 'admin_pin_hash';
  static const String pinDirtyKey = 'admin_pin_hash_dirty';
  static const String _salt = 'stok_takip_admin_pin_v1:';

  final AppDatabase _appDb;
  UserRole _role = UserRole.cashier;
  String? _pinHash;

  UserRole get role => _role;
  bool get isAdmin => _role == UserRole.admin;
  bool get hasPin => _pinHash != null && _pinHash!.isNotEmpty;

  static String hashPin(String pin) {
    final bytes = utf8.encode('$_salt${pin.trim()}');
    return sha256.convert(bytes).toString();
  }

  Future<void> load() async {
    final rows = await _appDb.db.query(
      'app_state',
      where: 'key IN (?, ?)',
      whereArgs: [roleKey, pinHashKey],
    );
    String? savedRole;
    String? savedHash;
    for (final r in rows) {
      final k = r['key'] as String;
      final v = r['value'] as String;
      if (k == roleKey) savedRole = v;
      if (k == pinHashKey) savedHash = v;
    }
    _pinHash = (savedHash != null && savedHash.isNotEmpty) ? savedHash : null;
    // PIN tanımlıysa ve cihazda admin oturumu açıksa admin olarak devam et; yoksa kasiyer.
    _role = (savedRole == 'admin' && hasPin) ? UserRole.admin : UserRole.cashier;
    notifyListeners();
  }

  Future<void> _putState(String key, String value) => _appDb.db.insert(
        'app_state',
        {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

  /// Yeni Admin PIN belirler (en az 4 haneli) ve Admin moduna geçer.
  Future<void> setPin(String pin, {bool switchToAdmin = true}) async {
    final cleaned = pin.trim();
    if (cleaned.length < 4) {
      throw ArgumentError('PIN en az 4 haneli olmalıdır.');
    }
    final hash = hashPin(cleaned);
    _pinHash = hash;
    await _putState(pinHashKey, hash);
    await _putState(pinDirtyKey, '1');
    if (switchToAdmin) {
      _role = UserRole.admin;
      await _putState(roleKey, 'admin');
    }
    notifyListeners();
  }

  bool verifyPin(String pin) {
    if (!hasPin) return false;
    return hashPin(pin) == _pinHash;
  }

  /// PIN doğruysa Admin modunu açar ve `true` döner.
  Future<bool> unlockAdmin(String pin) async {
    if (!verifyPin(pin)) return false;
    _role = UserRole.admin;
    await _putState(roleKey, 'admin');
    notifyListeners();
    return true;
  }

  /// Cihazı Kasiyer moduna kilitler.
  Future<void> lockToCashier() async {
    _role = UserRole.cashier;
    await _putState(roleKey, 'cashier');
    notifyListeners();
  }

  /// Buluttan (Supabase `app_settings`) çekilen PIN hash'ini yerel belleğe yansıtır.
  Future<void> reloadPinFromDb() async {
    final rows = await _appDb.db.query(
      'app_state',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [pinHashKey],
    );
    final latest = rows.isEmpty ? null : rows.first['value'] as String?;
    if (latest != null && latest.isNotEmpty && latest != _pinHash) {
      _pinHash = latest;
      notifyListeners();
    }
  }
}

/// Kasiyer ↔ Admin geçiş penceresi.
/// - PIN yoksa ilk kez Admin PIN oluşturma penceresi açılır.
/// - Kasiyer modundaysa Admin PIN girişi istenir.
/// - Admin modundaysa Kasiyer moduna kilitleme veya PIN değiştirme sunulur.
Future<void> showAdminAuthDialog(BuildContext context) async {
  final roleCtrl = context.read<RoleController>();
  await roleCtrl.reloadPinFromDb();
  if (!context.mounted) return;

  if (roleCtrl.isAdmin) {
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.admin_panel_settings),
            SizedBox(width: 8),
            Expanded(child: Text('Admin Modu Aktif')),
          ],
        ),
        content: const Text(
          'Şu an tüm alış fiyatları, mal kabul, rapor kârları ve yönetim araçları açık. '
          'Kasa kullanımı için Kasiyer moduna kilitleyebilirsiniz.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'change_pin'),
            child: const Text('PIN Değiştir'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Kapat'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, 'lock'),
            icon: const Icon(Icons.lock_outline),
            label: const Text('Kasiyer Moduna Kilitle'),
          ),
        ],
      ),
    );
    if (!context.mounted) return;
    if (action == 'lock') {
      await roleCtrl.lockToCashier();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Kasiyer moduna geçildi. Hassas veriler gizlendi.')),
        );
      }
    } else if (action == 'change_pin') {
      await _showSetPinDialog(context, isChange: true);
    }
    return;
  }

  if (!roleCtrl.hasPin) {
    await _showSetPinDialog(context, isChange: false);
    return;
  }

  // Kasiyer modunda + PIN tanımlı -> PIN sor.
  final pinCtrl = TextEditingController();
  String? errorText;
  final unlocked = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.lock_open_outlined),
            SizedBox(width: 8),
            Expanded(child: Text('Admin Girişi')),
          ],
        ),
        content: TextField(
          controller: pinCtrl,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          maxLength: 8,
          onSubmitted: (_) async {
            final ok = await roleCtrl.unlockAdmin(pinCtrl.text);
            if (!ctx.mounted) return;
            if (ok) {
              Navigator.pop(ctx, true);
            } else {
              setDialogState(() => errorText = 'PIN hatalı, tekrar deneyin.');
            }
          },
          decoration: InputDecoration(
            labelText: 'Admin PIN',
            border: const OutlineInputBorder(),
            errorText: errorText,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () async {
              final ok = await roleCtrl.unlockAdmin(pinCtrl.text);
              if (!ctx.mounted) return;
              if (ok) {
                Navigator.pop(ctx, true);
              } else {
                setDialogState(() => errorText = 'PIN hatalı, tekrar deneyin.');
              }
            },
            child: const Text('Giriş Yap'),
          ),
        ],
      ),
    ),
  );
  pinCtrl.dispose();
  if (unlocked == true && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Admin modu açıldı.')),
    );
  }
}

Future<void> _showSetPinDialog(BuildContext context, {required bool isChange}) async {
  final roleCtrl = context.read<RoleController>();
  SupabaseSyncService? sync;
  try {
    sync = context.read<SupabaseSyncService>();
  } catch (_) {}
  final messenger = ScaffoldMessenger.of(context);

  final pin1 = TextEditingController();
  final pin2 = TextEditingController();
  String? errorText;

  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: Text(isChange ? 'Admin PIN Değiştir' : 'Admin PIN Oluştur'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              isChange
                  ? 'Yeni 4–8 haneli Admin PIN kodunu girin. Tüm cihazlara senkronize edilir.'
                  : 'İlk kez Admin modu açılıyor. 4–8 haneli bir Admin PIN kodu belirleyin.',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pin1,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              maxLength: 8,
              decoration: const InputDecoration(
                labelText: 'Yeni PIN (en az 4 hane)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: pin2,
              obscureText: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              maxLength: 8,
              decoration: InputDecoration(
                labelText: 'PIN Tekrar',
                border: const OutlineInputBorder(),
                errorText: errorText,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () async {
              final p1 = pin1.text.trim();
              final p2 = pin2.text.trim();
              if (p1.length < 4) {
                setDialogState(() => errorText = 'PIN en az 4 haneli olmalı.');
                return;
              }
              if (p1 != p2) {
                setDialogState(() => errorText = 'PIN kodları eşleşmiyor.');
                return;
              }
              await roleCtrl.setPin(p1, switchToAdmin: true);
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            child: const Text('Kaydet'),
          ),
        ],
      ),
    ),
  );

  pin1.dispose();
  pin2.dispose();
  if (saved == true) {
    sync?.tryAutoSync();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          isChange ? 'Admin PIN güncellendi.' : 'Admin PIN oluşturuldu ve Admin modu açıldı.',
        ),
      ),
    );
  }
}
