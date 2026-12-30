import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/role_controller.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/supabase_auth_service.dart';
import 'package:stok_takip/data/supabase_sync_service.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/sales/sales_report_formatter.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('RoleController pending/cashier/admin/owner yetkilerini dogru raporlar', () {
    final ctrl = RoleController();
    expect(ctrl.role, UserRole.pending);
    expect(ctrl.isApproved, isFalse);
    expect(ctrl.isAdmin, isFalse);
    expect(ctrl.isOwner, isFalse);

    ctrl.setSessionRole(UserRole.cashier, username: 'kasa1');
    expect(ctrl.isApproved, isTrue);
    expect(ctrl.isAdmin, isFalse);
    expect(ctrl.isOwner, isFalse);
    expect(ctrl.username, 'kasa1');

    ctrl.setSessionRole(UserRole.admin, username: 'mudur');
    expect(ctrl.isApproved, isTrue);
    expect(ctrl.isAdmin, isTrue);
    expect(ctrl.isOwner, isFalse);

    ctrl.setSessionRole(UserRole.owner, username: 'ahmet');
    expect(ctrl.isApproved, isTrue);
    expect(ctrl.isAdmin, isTrue);
    expect(ctrl.isOwner, isTrue);

    ctrl.clear();
    expect(ctrl.role, UserRole.pending);
    expect(ctrl.username, isNull);
  });

  test('SupabaseAuthService kullanici adi dogrulama, giris ve oturum saklama', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);

    expect(SupabaseAuthService.usernameToEmail(' Ahmet '), 'ahmet@stoktakip.local');
    expect(() => SupabaseAuthService.validateUsername('ab'), throwsA(isA<SupabaseAuthException>()));
    expect(
      () => SupabaseAuthService.validateUsername('ahmet bey'),
      throwsA(isA<SupabaseAuthException>()),
    );

    final mockClient = MockClient((request) async {
      if (request.url.path.endsWith('/auth/v1/token')) {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['email'], 'ahmet@stoktakip.local');
        return http.Response(
          jsonEncode({
            'access_token': 'jwt-owner-123',
            'refresh_token': 'ref-owner-456',
            'expires_in': 3600,
            'user': {'id': 'uid-ahmet'},
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/rest/v1/user_roles')) {
        expect(request.headers['Authorization'], 'Bearer jwt-owner-123');
        return http.Response(jsonEncode([{'role': 'owner'}]), 200);
      }
      return http.Response('not found', 404);
    });

    final roleCtrl = RoleController();
    final auth = SupabaseAuthService(db, roleController: roleCtrl, client: mockClient);
    const cfg = SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123');

    final session = await auth.signIn(cfg, username: 'ahmet', password: 'secret-password');
    expect(session.role, UserRole.owner);
    expect(roleCtrl.isOwner, isTrue);
    expect(roleCtrl.isAdmin, isTrue);

    // Yeniden yuklemede oturum ve rol korunur
    final roleCtrl2 = RoleController();
    final auth2 = SupabaseAuthService(db, roleController: roleCtrl2, client: mockClient);
    await auth2.load();
    expect(auth2.isSignedIn, isTrue);
    expect(auth2.currentRole, UserRole.owner);
    expect(roleCtrl2.isOwner, isTrue);

    // Uygulamadan owner rolu atanamaz
    expect(
      () => auth.updateUserRole(cfg, userId: 'other', newRole: UserRole.owner),
      throwsA(isA<SupabaseAuthException>()),
    );
  });

  test('Kasiyer modunda rapor paylasim metni tahmini net kari gizler', () {
    const summary = SalesReportSummary(
      saleCount: 2,
      subtotalKurus: 20000,
      finalTotalKurus: 20000,
      totalAdjustmentKurus: 0,
      adjustedSaleCount: 0,
      cashTotalKurus: 20000,
      cardTotalKurus: 0,
      totalCostKurus: 12000,
      costedRevenueKurus: 20000,
      byProduct: [],
    );

    final cashierText = formatSalesReportText(
      periodTitle: 'Gün Sonu Raporu',
      from: DateTime(2026, 12, 27, 8, 0),
      to: DateTime(2026, 12, 27, 22, 0),
      summary: summary,
      includeProfit: false,
    );
    final adminText = formatSalesReportText(
      periodTitle: 'Gün Sonu Raporu',
      from: DateTime(2026, 12, 27, 8, 0),
      to: DateTime(2026, 12, 27, 22, 0),
      summary: summary,
      includeProfit: true,
    );

    expect(cashierText, isNot(contains('Tahmini Net Kâr')));
    expect(adminText, contains('Tahmini Net Kâr'));
  });
}
