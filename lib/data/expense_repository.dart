import '../domain/models.dart';
import 'app_database.dart';

class ExpenseRepository {
  ExpenseRepository(this._appDb);
  final AppDatabase _appDb;

  Future<void> insert(Expense expense) => _appDb.db.insert('expenses', {
        ...expense.toMap(),
        'is_dirty': 1,
      });

  Future<void> update(Expense expense) => _appDb.db.update(
        'expenses',
        {
          ...expense.toMap(),
          'is_dirty': 1,
        },
        where: 'id = ?',
        whereArgs: [expense.id],
      );

  /// Gideri soft-delete ile kaldırır (Supabase REVOKE DELETE kuralıyla uyumlu).
  Future<void> softDelete(String id) => _appDb.db.update(
        'expenses',
        {'is_deleted': 1, 'is_dirty': 1},
        where: 'id = ?',
        whereArgs: [id],
      );

  /// Gider kaydı bulunan tüm (yıl, ay) çiftlerini en yeniden eskiye döndürür.
  Future<List<({int year, int month})>> listAvailableMonths() async {
    final rows = await _appDb.db.rawQuery(
      'SELECT expense_date FROM expenses WHERE COALESCE(is_deleted, 0) = 0',
    );
    final set = <({int year, int month})>{};
    for (final r in rows) {
      final d = DateTime.parse(r['expense_date'] as String).toLocal();
      set.add((year: d.year, month: d.month));
    }
    final list = set.toList()
      ..sort((a, b) {
        final y = b.year.compareTo(a.year);
        return y != 0 ? y : b.month.compareTo(a.month);
      });
    return list;
  }

  /// Belirli tarih aralığındaki (veya tüm) aktif giderleri en yeniden eskiye listeler.
  Future<List<Expense>> listExpenses({
    DateTime? from,
    DateTime? to,
    String? category,
    int limit = 500,
  }) async {
    final rows = await _appDb.db.query(
      'expenses',
      where: 'COALESCE(is_deleted, 0) = 0',
      orderBy: 'expense_date DESC, rowid DESC',
    );
    final fromLocal = from?.toLocal();
    final toLocal = to?.toLocal();
    final results = <Expense>[];
    for (final m in rows) {
      final e = Expense.fromMap(m);
      if (fromLocal != null && e.expenseDate.isBefore(fromLocal)) continue;
      if (toLocal != null && !e.expenseDate.isBefore(toLocal)) continue;
      if (category != null && category.isNotEmpty && e.category != category) continue;
      results.add(e);
      if (results.length >= limit) break;
    }
    results.sort((a, b) => b.expenseDate.compareTo(a.expenseDate));
    return results;
  }

  /// Belirli tarih aralığındaki gider özetini (toplam, nakit/kart, kategori kırılımı) döndürür.
  Future<ExpenseSummary> getSummary({
    DateTime? from,
    DateTime? to,
  }) async {
    final items = await listExpenses(from: from, to: to, limit: 100000);
    if (items.isEmpty) return ExpenseSummary.empty;
    var total = 0;
    var cash = 0;
    var card = 0;
    final byCategory = <String, int>{};
    for (final e in items) {
      total += e.amountKurus;
      if (e.paymentMethod == PaymentMethod.card) {
        card += e.amountKurus;
      } else {
        cash += e.amountKurus;
      }
      byCategory[e.category] = (byCategory[e.category] ?? 0) + e.amountKurus;
    }
    return ExpenseSummary(
      count: items.length,
      totalKurus: total,
      cashTotalKurus: cash,
      cardTotalKurus: card,
      byCategory: byCategory,
    );
  }
}
