import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/expense_repository.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/sales/sales_report_formatter.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('ExpenseRepository ekleme, guncelleme, soft-delete ve aylik ozet hesaplama', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    final repo = ExpenseRepository(db);

    await repo.insert(Expense(
      id: 'exp-1',
      expenseDate: DateTime(2026, 12, 5, 10, 0),
      category: 'Kira',
      amountKurus: 2500000, // 25.000 TL
      paymentMethod: PaymentMethod.card,
      note: 'Aralik dukkan kirasi',
    ));
    await repo.insert(Expense(
      id: 'exp-2',
      expenseDate: DateTime(2026, 12, 12, 14, 0),
      category: 'Elektrik',
      amountKurus: 350000, // 3.500 TL
      paymentMethod: PaymentMethod.cash,
    ));
    await repo.insert(Expense(
      id: 'exp-3',
      expenseDate: DateTime(2026, 11, 20, 12, 0),
      category: 'Yemek / Çay',
      amountKurus: 150000, // Kasim ayi
      paymentMethod: PaymentMethod.cash,
    ));

    final decSummary = await repo.getSummary(
      from: DateTime(2026, 12, 1),
      to: DateTime(2027, 1, 1),
    );
    expect(decSummary.count, 2);
    expect(decSummary.totalKurus, 2850000);
    expect(decSummary.cashTotalKurus, 350000);
    expect(decSummary.cardTotalKurus, 2500000);
    expect(decSummary.byCategory['Kira'], 2500000);
    expect(decSummary.byCategory['Elektrik'], 350000);

    // Guncelle
    await repo.update(Expense(
      id: 'exp-2',
      expenseDate: DateTime(2026, 12, 12, 14, 0),
      category: 'Elektrik',
      amountKurus: 400000,
      paymentMethod: PaymentMethod.cash,
      note: 'Fatura guncellendi',
    ));
    final afterUpdate = await repo.getSummary(
      from: DateTime(2026, 12, 1),
      to: DateTime(2027, 1, 1),
    );
    expect(afterUpdate.totalKurus, 2900000);

    // Soft-delete
    await repo.softDelete('exp-1');
    final afterDelete = await repo.getSummary(
      from: DateTime(2026, 12, 1),
      to: DateTime(2027, 1, 1),
    );
    expect(afterDelete.count, 1);
    expect(afterDelete.totalKurus, 400000);
  });

  test('formatSalesReportText giderler dusulerek ay sonu net karini hesaplar', () {
    const summary = SalesReportSummary(
      saleCount: 10,
      subtotalKurus: 500000,
      finalTotalKurus: 500000,
      totalAdjustmentKurus: 0,
      adjustedSaleCount: 0,
      cashTotalKurus: 300000,
      cardTotalKurus: 200000,
      totalCostKurus: 300000,
      costedRevenueKurus: 500000,
      byProduct: [],
    );

    final adminText = formatSalesReportText(
      periodTitle: 'Aralık 2026 Satış Raporu',
      from: DateTime(2026, 12, 1),
      to: DateTime(2027, 1, 1),
      summary: summary,
      includeProfit: true,
      totalExpensesKurus: 120000, // 1.200 TL gider
    );
    expect(adminText, contains('Brüt Satış Kârı: +2.000,00 ₺'));
    expect(adminText, contains('Dönem Giderleri: -1.200,00 ₺'));
    expect(adminText, contains('Net Kâr (Giderler Sonrası): +800,00 ₺'));

    final cashierText = formatSalesReportText(
      periodTitle: 'Aralık 2026 Satış Raporu',
      from: DateTime(2026, 12, 1),
      to: DateTime(2027, 1, 1),
      summary: summary,
      includeProfit: false,
      totalExpensesKurus: 120000,
    );
    expect(cashierText, isNot(contains('Giderleri')));
    expect(cashierText, isNot(contains('Kâr')));
  });
}
