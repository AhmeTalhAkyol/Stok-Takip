import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/role_controller.dart';
import '../../data/supabase_auth_service.dart';
import '../../data/supabase_sync_service.dart';
import '../home_screen.dart';

/// Supabase yapılandırılmışsa kullanıcı oturumunu ve rol onayını denetler.
/// Supabase yapılandırılmamışsa (tamamen çevrim dışı mod) doğrudan ana ekrana geçer.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key, this.authenticatedBuilder});

  final WidgetBuilder? authenticatedBuilder;

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  SupabaseConfig? _config;
  bool _loadingConfig = true;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    final cfg = await context.read<SupabaseSyncService>().loadConfig();
    if (!mounted) return;
    final auth = context.read<SupabaseAuthService>();
    if (!cfg.isConfigured) {
      context.read<RoleController>().setSessionRole(UserRole.admin);
    } else if (!auth.isSignedIn) {
      context.read<RoleController>().clear();
    }
    setState(() {
      _config = cfg;
      _loadingConfig = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    // Veri Aktarımı ekranından Supabase URL/Key kaydedildiğinde anında tepki ver.
    context.select<SupabaseSyncService, int>((s) => s.configRevision);
    final cfg = context.read<SupabaseSyncService>().cachedConfig ?? _config;

    if (_loadingConfig || cfg == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final auth = context.watch<SupabaseAuthService>();
    final roleCtrl = context.read<RoleController>();

    if (!cfg.isConfigured) {
      if (!auth.isSignedIn && !roleCtrl.isAdmin) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) context.read<RoleController>().setSessionRole(UserRole.admin);
        });
      }
      return widget.authenticatedBuilder?.call(context) ?? const HomeScreen();
    }

    if (!auth.isSignedIn) {
      if (roleCtrl.isApproved) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) context.read<RoleController>().clear();
        });
      }
      return LoginScreen(config: cfg);
    }
    if (!auth.currentRole.isApproved) {
      return PendingApprovalScreen(config: cfg);
    }
    return widget.authenticatedBuilder?.call(context) ?? const HomeScreen();
  }
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.config});
  final SupabaseConfig config;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  bool _isSignUp = false;
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _passwordConfirmCtrl = TextEditingController();

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _passwordConfirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final username = _usernameCtrl.text.trim();
    final password = _passwordCtrl.text;

    if (_isSignUp && password != _passwordConfirmCtrl.text) {
      setState(() => _error = 'Şifreler eşleşmiyor.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    final auth = context.read<SupabaseAuthService>();
    final sync = context.read<SupabaseSyncService>();
    try {
      final session = _isSignUp
          ? await auth.signUp(widget.config, username: username, password: password)
          : await auth.signIn(widget.config, username: username, password: password);
      if (session.role.isApproved) {
        sync.tryAutoSync();
      }
    } on SupabaseAuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'Bağlantı hatası: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.inventory_2_rounded,
                        size: 48,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Stok Takip',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 16),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: Text('Giriş Yap')),
                          ButtonSegment(value: true, label: Text('Kayıt Ol')),
                        ],
                        selected: {_isSignUp},
                        onSelectionChanged: _busy
                            ? null
                            : (s) => setState(() {
                                  _isSignUp = s.first;
                                  _error = null;
                                }),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _usernameCtrl,
                        enabled: !_busy,
                        textInputAction: TextInputAction.next,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: 'Kullanıcı Adı',
                          hintText: 'örn. ahmet veya kasa1',
                          prefixIcon: Icon(Icons.person_outline),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _passwordCtrl,
                        enabled: !_busy,
                        obscureText: _obscure,
                        textInputAction:
                            _isSignUp ? TextInputAction.next : TextInputAction.done,
                        onSubmitted: _isSignUp ? null : (_) => _submit(),
                        decoration: InputDecoration(
                          labelText: 'Şifre',
                          hintText: 'En az 6 karakter',
                          prefixIcon: const Icon(Icons.lock_outline),
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            onPressed: () => setState(() => _obscure = !_obscure),
                            icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
                          ),
                        ),
                      ),
                      if (_isSignUp) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: _passwordConfirmCtrl,
                          enabled: !_busy,
                          obscureText: _obscure,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _submit(),
                          decoration: const InputDecoration(
                            labelText: 'Şifre Tekrar',
                            prefixIcon: Icon(Icons.lock_outline),
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      FilledButton(
                        onPressed: _busy ? null : _submit,
                        child: _busy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Text(_isSignUp ? 'Kayıt Ol' : 'Giriş Yap'),
                      ),
                      if (_isSignUp) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Yeni kayıt olan hesaplar yönetici onayından sonra aktif olur.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PendingApprovalScreen extends StatefulWidget {
  const PendingApprovalScreen({super.key, required this.config});
  final SupabaseConfig config;

  @override
  State<PendingApprovalScreen> createState() => _PendingApprovalScreenState();
}

class _PendingApprovalScreenState extends State<PendingApprovalScreen> {
  bool _checking = false;
  String? _message;

  Future<void> _checkRole() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _message = null;
    });
    final auth = context.read<SupabaseAuthService>();
    final sync = context.read<SupabaseSyncService>();
    try {
      final role = await auth.refreshMyRole(widget.config);
      if (role != null && role.isApproved) {
        sync.tryAutoSync();
      } else if (mounted) {
        setState(() => _message = 'Hesabınız hâlâ onay bekliyor.');
      }
    } catch (e) {
      if (mounted) setState(() => _message = 'Kontrol edilemedi: $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _signOut() async {
    await context.read<SupabaseAuthService>().signOut(widget.config);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final username = context.watch<SupabaseAuthService>().session?.username ?? '';
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.hourglass_top_rounded,
                        size: 48,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Onay Bekleniyor',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '"$username" hesabınız oluşturuldu. '
                        'Bir yönetici size rol (Kasiyer veya Admin) atadığında uygulamayı kullanabilirsiniz.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium,
                      ),
                      if (_message != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _message!,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: _checking ? null : _checkRole,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Durumu Kontrol Et'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _checking ? null : _signOut,
                        icon: const Icon(Icons.logout),
                        label: const Text('Çıkış Yap'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
