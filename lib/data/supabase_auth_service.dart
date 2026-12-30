import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';

import '../core/role_controller.dart';
import 'app_database.dart';
import 'supabase_sync_service.dart';

class AuthSession {
  const AuthSession({
    required this.userId,
    required this.username,
    required this.role,
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });

  final String userId;
  final String username;
  final UserRole role;
  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;

  bool get isExpired =>
      DateTime.now().toUtc().isAfter(expiresAt.toUtc().subtract(const Duration(seconds: 60)));

  AuthSession copyWith({
    UserRole? role,
    String? accessToken,
    String? refreshToken,
    DateTime? expiresAt,
  }) =>
      AuthSession(
        userId: userId,
        username: username,
        role: role ?? this.role,
        accessToken: accessToken ?? this.accessToken,
        refreshToken: refreshToken ?? this.refreshToken,
        expiresAt: expiresAt ?? this.expiresAt,
      );

  Map<String, Object?> toJson() => {
        'userId': userId,
        'username': username,
        'role': role.dbValue,
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'expiresAt': expiresAt.toUtc().toIso8601String(),
      };

  factory AuthSession.fromJson(Map<String, dynamic> j) => AuthSession(
        userId: (j['userId'] as String?) ?? '',
        username: (j['username'] as String?) ?? '',
        role: UserRole.fromDb(j['role'] as String?),
        accessToken: (j['accessToken'] as String?) ?? '',
        refreshToken: (j['refreshToken'] as String?) ?? '',
        expiresAt: DateTime.tryParse((j['expiresAt'] as String?) ?? '')?.toUtc() ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
}

class ManagedUser {
  const ManagedUser({
    required this.userId,
    required this.username,
    required this.role,
    required this.createdAt,
  });

  final String userId;
  final String username;
  final UserRole role;
  final DateTime createdAt;

  factory ManagedUser.fromJson(Map<String, dynamic> j) => ManagedUser(
        userId: j['user_id'] as String,
        username: j['username'] as String,
        role: UserRole.fromDb(j['role'] as String?),
        createdAt: DateTime.tryParse((j['created_at'] as String?) ?? '')?.toLocal() ??
            DateTime.now(),
      );
}

class SupabaseAuthException implements Exception {
  const SupabaseAuthException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// E-postasız kullanıcı adı + şifre tabanlı Supabase Auth ve rol yönetimi servisi.
class SupabaseAuthService extends ChangeNotifier {
  SupabaseAuthService(
    this._appDb, {
    RoleController? roleController,
    http.Client? client,
  })  : _roleController = roleController,
        _client = client ?? http.Client();

  static const String _sessionKey = 'supabase_auth_session';
  static const String _emailDomain = 'stoktakip.local';
  static final RegExp _usernamePattern = RegExp(r'^[a-z0-9._-]{3,32}$');

  final AppDatabase _appDb;
  final RoleController? _roleController;
  final http.Client _client;

  AuthSession? _session;
  AuthSession? get session => _session;
  bool get isSignedIn => _session != null && _session!.userId.isNotEmpty;
  UserRole get currentRole => _session?.role ?? UserRole.pending;

  static String normalizeUsername(String raw) => raw.trim().toLowerCase();

  static String validateUsername(String raw) {
    final normalized = normalizeUsername(raw);
    if (!_usernamePattern.hasMatch(normalized)) {
      throw const SupabaseAuthException(
        'Kullanıcı adı 3–32 karakter olmalı; yalnızca küçük harf (a-z), rakam, nokta, alt çizgi veya tire içerebilir.',
      );
    }
    return normalized;
  }

  static String usernameToEmail(String username) => '${validateUsername(username)}@$_emailDomain';

  Future<void> load() async {
    final rows = await _appDb.db.query(
      'app_state',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [_sessionKey],
    );
    if (rows.isEmpty) {
      _session = null;
      _roleController?.clear();
      notifyListeners();
      return;
    }
    try {
      final decoded = jsonDecode(rows.first['value'] as String) as Map<String, dynamic>;
      final loaded = AuthSession.fromJson(decoded);
      if (loaded.userId.isEmpty || loaded.refreshToken.isEmpty) {
        _session = null;
        _roleController?.clear();
      } else {
        _session = loaded;
        _roleController?.setSessionRole(loaded.role, username: loaded.username);
      }
    } catch (_) {
      _session = null;
      _roleController?.clear();
    }
    notifyListeners();
  }

  Future<void> _saveSession(AuthSession session) async {
    _session = session;
    await _appDb.db.insert(
      'app_state',
      {'key': _sessionKey, 'value': jsonEncode(session.toJson())},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _roleController?.setSessionRole(session.role, username: session.username);
    notifyListeners();
  }

  Future<void> _clearSessionLocal() async {
    _session = null;
    await _appDb.db.delete('app_state', where: 'key = ?', whereArgs: [_sessionKey]);
    _roleController?.clear();
    notifyListeners();
  }

  Future<AuthSession> signUp(
    SupabaseConfig config, {
    required String username,
    required String password,
  }) async {
    if (!config.isConfigured) {
      throw const SupabaseAuthException('Supabase bağlantısı yapılandırılmamış.');
    }
    final cleanUsername = validateUsername(username);
    if (password.length < 6) {
      throw const SupabaseAuthException('Şifre en az 6 karakter olmalıdır.');
    }
    final email = '$cleanUsername@$_emailDomain';
    final uri = Uri.parse('${config.normalizedUrl}/auth/v1/signup');
    final resp = await _client.post(
      uri,
      headers: {
        'apikey': config.anonKey.trim(),
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'email': email,
        'password': password,
        'data': {'username': cleanUsername},
      }),
    );
    final body = _tryDecodeMap(resp.body);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw SupabaseAuthException(_friendlyAuthError(body, resp.statusCode, isSignUp: true));
    }

    final accessToken = (body?['access_token'] as String?) ?? '';
    final refreshToken = (body?['refresh_token'] as String?) ?? '';
    final user = body?['user'] as Map<String, dynamic>?;
    final userId = (user?['id'] as String?) ?? '';
    final expiresIn = (body?['expires_in'] as num?)?.toInt() ?? 3600;

    if (accessToken.isEmpty || userId.isEmpty) {
      throw const SupabaseAuthException(
        'Kayıt oluşturuldu ancak oturum başlatılamadı. '
        'Supabase Dashboard > Authentication > Providers > Email bölümünden "Confirm email" seçeneğini kapatın.',
      );
    }

    final role = await _fetchRole(config, accessToken: accessToken, userId: userId);
    final session = AuthSession(
      userId: userId,
      username: cleanUsername,
      role: role,
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
    );
    await _saveSession(session);
    return session;
  }

  Future<AuthSession> signIn(
    SupabaseConfig config, {
    required String username,
    required String password,
  }) async {
    if (!config.isConfigured) {
      throw const SupabaseAuthException('Supabase bağlantısı yapılandırılmamış.');
    }
    final cleanUsername = validateUsername(username);
    if (password.isEmpty) {
      throw const SupabaseAuthException('Şifre boş olamaz.');
    }
    final email = '$cleanUsername@$_emailDomain';
    final uri = Uri.parse('${config.normalizedUrl}/auth/v1/token?grant_type=password');
    final resp = await _client.post(
      uri,
      headers: {
        'apikey': config.anonKey.trim(),
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'email': email,
        'password': password,
      }),
    );
    final body = _tryDecodeMap(resp.body);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw SupabaseAuthException(_friendlyAuthError(body, resp.statusCode, isSignUp: false));
    }

    final accessToken = (body?['access_token'] as String?) ?? '';
    final refreshToken = (body?['refresh_token'] as String?) ?? '';
    final user = body?['user'] as Map<String, dynamic>?;
    final userId = (user?['id'] as String?) ?? '';
    final expiresIn = (body?['expires_in'] as num?)?.toInt() ?? 3600;
    if (accessToken.isEmpty || userId.isEmpty) {
      throw const SupabaseAuthException('Giriş yanıtı geçersiz.');
    }

    final role = await _fetchRole(config, accessToken: accessToken, userId: userId);
    final session = AuthSession(
      userId: userId,
      username: cleanUsername,
      role: role,
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
    );
    await _saveSession(session);
    return session;
  }

  /// Geçerli bir JWT access token döndürür; süresi dolmuşsa refresh token ile yeniler.
  Future<String?> getValidAccessToken(SupabaseConfig config) async {
    final current = _session;
    if (current == null || current.accessToken.isEmpty) return null;
    if (!current.isExpired) return current.accessToken;
    if (!config.isConfigured || current.refreshToken.isEmpty) return null;

    final uri = Uri.parse('${config.normalizedUrl}/auth/v1/token?grant_type=refresh_token');
    final resp = await _client.post(
      uri,
      headers: {
        'apikey': config.anonKey.trim(),
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'refresh_token': current.refreshToken}),
    );
    if (resp.statusCode == 400 || resp.statusCode == 401) {
      await _clearSessionLocal();
      return null;
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw SupabaseAuthException('Oturum yenilenemedi (${resp.statusCode}).');
    }
    final body = _tryDecodeMap(resp.body);
    final newAccess = (body?['access_token'] as String?) ?? '';
    final newRefresh = (body?['refresh_token'] as String?) ?? current.refreshToken;
    final expiresIn = (body?['expires_in'] as num?)?.toInt() ?? 3600;
    if (newAccess.isEmpty) return null;

    final updated = current.copyWith(
      accessToken: newAccess,
      refreshToken: newRefresh,
      expiresAt: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
    );
    await _saveSession(updated);
    return newAccess;
  }

  /// Kullanıcının güncel rolünü Supabase `user_roles` tablosundan çeker.
  Future<UserRole?> refreshMyRole(SupabaseConfig config) async {
    final current = _session;
    if (current == null) return null;
    final token = await getValidAccessToken(config);
    if (token == null) return null;
    final latestRole = await _fetchRole(config, accessToken: token, userId: current.userId);
    if (latestRole != _session?.role && _session != null) {
      await _saveSession(_session!.copyWith(role: latestRole));
    }
    return latestRole;
  }

  Future<UserRole> _fetchRole(
    SupabaseConfig config, {
    required String accessToken,
    required String userId,
  }) async {
    final uri = Uri.parse(
      '${config.normalizedUrl}/rest/v1/user_roles?select=role&user_id=eq.$userId&limit=1',
    );
    final resp = await _client.get(
      uri,
      headers: {
        'apikey': config.anonKey.trim(),
        'Authorization': 'Bearer $accessToken',
      },
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw SupabaseAuthException('Kullanıcı rolü okunamadı (${resp.statusCode}).');
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is List && decoded.isNotEmpty) {
      final first = decoded.first as Map<String, dynamic>;
      return UserRole.fromDb(first['role'] as String?);
    }
    return UserRole.pending;
  }

  /// Admin/Owner için kullanıcı listesini çeker (RLS sayesinde owner adminlere hiç gelmez).
  Future<List<ManagedUser>> listUsers(SupabaseConfig config) async {
    final token = await getValidAccessToken(config);
    if (token == null) {
      throw const SupabaseAuthException('Oturum açık değil.');
    }
    final uri = Uri.parse(
      '${config.normalizedUrl}/rest/v1/user_roles?select=user_id,username,role,created_at&order=created_at.asc',
    );
    final resp = await _client.get(
      uri,
      headers: {
        'apikey': config.anonKey.trim(),
        'Authorization': 'Bearer $token',
      },
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw SupabaseAuthException('Kullanıcı listesi alınamadı (${resp.statusCode}).');
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! List) return const [];
    return decoded
        .cast<Map<String, dynamic>>()
        .map(ManagedUser.fromJson)
        .toList(growable: false);
  }

  /// Başka bir kullanıcının rolünü günceller (`pending` / `cashier` / `admin`).
  Future<void> updateUserRole(
    SupabaseConfig config, {
    required String userId,
    required UserRole newRole,
  }) async {
    if (newRole == UserRole.owner) {
      throw const SupabaseAuthException('Kurucu (owner) rolü uygulamadan atanamaz.');
    }
    final token = await getValidAccessToken(config);
    if (token == null) {
      throw const SupabaseAuthException('Oturum açık değil.');
    }
    final uri = Uri.parse('${config.normalizedUrl}/rest/v1/user_roles?user_id=eq.$userId');
    final resp = await _client.patch(
      uri,
      headers: {
        'apikey': config.anonKey.trim(),
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
        'Prefer': 'return=minimal',
      },
      body: jsonEncode({'role': newRole.dbValue}),
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw SupabaseAuthException('Rol güncellenemedi (${resp.statusCode}): ${resp.body}');
    }
  }

  Future<void> signOut(SupabaseConfig config) async {
    final token = _session?.accessToken;
    if (config.isConfigured && token != null && token.isNotEmpty) {
      try {
        final uri = Uri.parse('${config.normalizedUrl}/auth/v1/logout');
        await _client.post(
          uri,
          headers: {
            'apikey': config.anonKey.trim(),
            'Authorization': 'Bearer $token',
          },
        );
      } catch (_) {}
    }
    await _clearSessionLocal();
  }

  static Map<String, dynamic>? _tryDecodeMap(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  static String _friendlyAuthError(
    Map<String, dynamic>? body,
    int statusCode, {
    required bool isSignUp,
  }) {
    final raw = ((body?['msg'] ?? body?['error_description'] ?? body?['message']) as String? ?? '')
        .toLowerCase();
    if (raw.contains('invalid login credentials')) {
      return 'Kullanıcı adı veya şifre hatalı.';
    }
    if (raw.contains('already registered') || raw.contains('user already exists')) {
      return 'Bu kullanıcı adı zaten kayıtlı.';
    }
    if (raw.contains('email not confirmed')) {
      return 'Hesap onaylanmamış. Supabase Dashboard > Auth > Email bölümünden "Confirm email" ayarını kapatın.';
    }
    if (raw.contains('password')) {
      return 'Şifre en az 6 karakter olmalıdır.';
    }
    if (raw.contains('signups not allowed')) {
      return 'Yeni kullanıcı kaydı kapalı.';
    }
    return isSignUp
        ? 'Kayıt başarısız ($statusCode).'
        : 'Giriş başarısız ($statusCode).';
  }
}
