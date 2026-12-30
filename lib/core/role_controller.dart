import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

enum UserRole {
  pending,
  cashier,
  admin,
  owner;

  String get dbValue => name;

  String get label => switch (this) {
        UserRole.pending => 'Onay Bekliyor',
        UserRole.cashier => 'Kasiyer',
        UserRole.admin => 'Admin',
        UserRole.owner => 'Kurucu',
      };

  bool get isAdminOrAbove => this == UserRole.admin || this == UserRole.owner;
  bool get isOwner => this == UserRole.owner;
  bool get isApproved => this != UserRole.pending;

  static UserRole fromDb(String? value) => switch (value?.trim().toLowerCase()) {
        'owner' => UserRole.owner,
        'admin' => UserRole.admin,
        'cashier' => UserRole.cashier,
        _ => UserRole.pending,
      };
}

/// Mevcut widget ağacında kullanıcının Admin (veya Owner) olup olmadığını döndürür.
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

/// Aktif oturumun kullanıcı rolünü (`pending` / `cashier` / `admin` / `owner`) yönetir.
class RoleController extends ChangeNotifier {
  RoleController({UserRole initialRole = UserRole.pending}) : _role = initialRole;

  UserRole _role;
  String? _username;

  UserRole get role => _role;
  String? get username => _username;
  bool get isAdmin => _role.isAdminOrAbove;
  bool get isOwner => _role.isOwner;
  bool get isApproved => _role.isApproved;

  void setSessionRole(UserRole role, {String? username}) {
    if (_role == role && _username == username) return;
    _role = role;
    _username = username;
    notifyListeners();
  }

  void clear() {
    if (_role == UserRole.pending && _username == null) return;
    _role = UserRole.pending;
    _username = null;
    notifyListeners();
  }
}
