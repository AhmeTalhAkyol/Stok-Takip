import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/role_controller.dart';
import '../../data/supabase_auth_service.dart';
import '../../data/supabase_sync_service.dart';

/// Admin ve Kurucu (owner) için kullanıcı onaylama ve rol yönetim ekranı.
/// RLS politikası gereği `owner` hesabı `admin` kullanıcıların listesinde hiç görünmez.
class UserManagementScreen extends StatefulWidget {
  const UserManagementScreen({super.key});

  @override
  State<UserManagementScreen> createState() => _UserManagementScreenState();
}

class _UserManagementScreenState extends State<UserManagementScreen> {
  bool _loading = true;
  String? _error;
  List<ManagedUser> _users = const [];
  final Set<String> _updatingIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final sync = context.read<SupabaseSyncService>();
    final auth = context.read<SupabaseAuthService>();
    try {
      final cfg = await sync.loadConfig();
      final list = await auth.listUsers(cfg);
      if (!mounted) return;
      setState(() {
        _users = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _changeRole(ManagedUser user, UserRole newRole) async {
    if (user.role == newRole || _updatingIds.contains(user.userId)) return;
    setState(() => _updatingIds.add(user.userId));
    final sync = context.read<SupabaseSyncService>();
    final auth = context.read<SupabaseAuthService>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      final cfg = await sync.loadConfig();
      await auth.updateUserRole(cfg, userId: user.userId, newRole: newRole);
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('"${user.username}" rolü ${newRole.label} olarak güncellendi.')),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text('Rol güncellenemedi: $e'),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _updatingIds.remove(user.userId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final myUserId = context.watch<SupabaseAuthService>().session?.userId;
    final dateFmt = DateFormat('dd.MM.yyyy HH:mm');

    return Scaffold(
      appBar: AppBar(
        title: const Text('Kullanıcılar & Roller'),
        actions: [
          IconButton(
            tooltip: 'Yenile',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: _load, child: const Text('Tekrar Dene')),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: _users.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: const [
                            SizedBox(
                              height: 260,
                              child: Center(child: Text('Kayıtlı kullanıcı bulunamadı.')),
                            ),
                          ],
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(12),
                          itemCount: _users.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (_, i) {
                            final u = _users[i];
                            final isSelf = u.userId == myUserId;
                            final isOwner = u.role == UserRole.owner;
                            final busy = _updatingIds.contains(u.userId);
                            final canEdit = !isSelf && !isOwner;

                            return Card(
                              child: ListTile(
                                leading: CircleAvatar(
                                  backgroundColor: switch (u.role) {
                                    UserRole.owner => theme.colorScheme.tertiaryContainer,
                                    UserRole.admin => theme.colorScheme.primaryContainer,
                                    UserRole.cashier => theme.colorScheme.secondaryContainer,
                                    UserRole.pending => theme.colorScheme.errorContainer,
                                  },
                                  child: Icon(
                                    switch (u.role) {
                                      UserRole.owner => Icons.verified_user,
                                      UserRole.admin => Icons.admin_panel_settings,
                                      UserRole.cashier => Icons.point_of_sale,
                                      UserRole.pending => Icons.hourglass_empty,
                                    },
                                  ),
                                ),
                                title: Text(isSelf ? '${u.username} (Siz)' : u.username),
                                subtitle: Text('Kayıt: ${dateFmt.format(u.createdAt)}'),
                                trailing: busy
                                    ? const SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : canEdit
                                        ? DropdownButton<UserRole>(
                                            value: u.role,
                                            underline: const SizedBox.shrink(),
                                            items: const [
                                              DropdownMenuItem(
                                                value: UserRole.pending,
                                                child: Text('Onay Bekliyor'),
                                              ),
                                              DropdownMenuItem(
                                                value: UserRole.cashier,
                                                child: Text('Kasiyer'),
                                              ),
                                              DropdownMenuItem(
                                                value: UserRole.admin,
                                                child: Text('Admin'),
                                              ),
                                            ],
                                            onChanged: (next) {
                                              if (next != null) _changeRole(u, next);
                                            },
                                          )
                                        : Chip(label: Text(u.role.label)),
                              ),
                            );
                          },
                        ),
                ),
    );
  }
}
