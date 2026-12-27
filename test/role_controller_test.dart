import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/role_controller.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/sales/sales_report_formatter.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('RoleController varsayilan olarak Kasiyer baslar, PIN ile Admin acilir/kilitlenir',
      () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);

    final ctrl = RoleController(db);
    await ctrl.load();
    expect(ctrl.role, UserRole.cashier);
    expect(ctrl.isAdmin, isFalse);
    expect(ctrl.hasPin, isFalse);

    // 4 haneden kisa PIN reddedilir
    expect(() => ctrl.setPin('123'), throwsArgumentError);

    // PIN belirle -> otomatik Admin olur
    await ctrl.setPin('1234');
    expect(ctrl.hasPin, isTrue);
    expect(ctrl.isAdmin, isTrue);

    // Kasiyer moduna kilitle
    await ctrl.lockToCashier();
    expect(ctrl.isAdmin, isFalse);

    // Yanlis PIN acmaz
    expect(await ctrl.unlockAdmin('9999'), isFalse);
    expect(ctrl.isAdmin, isFalse);

    // Dogru PIN acar
    expect(await ctrl.unlockAdmin('1234'), isTrue);
    expect(ctrl.isAdmin, isTrue);

    // Uygulama kapatilip yeniden acildiginda PIN korunur ama guvenli olarak Kasiyer baslar
    final reloaded = RoleController(db);
    await reloaded.load();
    expect(reloaded.hasPin, isTrue);
    expect(reloaded.isAdmin, isFalse);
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
