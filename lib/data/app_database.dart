import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class AppDatabase {
  AppDatabase._(this.db);
  final Database db;

  static const _version = 15;

  /// [path] verilmezse uygulamanın veritabanı klasörü kullanılır.
  /// Testlerde [inMemoryDatabasePath] verilebilir.
  static Future<AppDatabase> open({String? path}) async {
    final dbPath = path ?? p.join(await getDatabasesPath(), 'stok_takip.db');
    final db = await openDatabase(
      dbPath,
      version: _version,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: _onCreate,
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 2) await _createAppState(db);
        if (oldV < 3) {
          await db.execute(
            'ALTER TABLE products ADD COLUMN is_weighted INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldV < 4) await _createSalesTables(db);
        if (oldV < 5) {
          await db.execute(
            'ALTER TABLE products ADD COLUMN vat_rate INTEGER NOT NULL DEFAULT 1',
          );
        }
        if (oldV < 6) {
          await db.execute(
            'ALTER TABLE products ADD COLUMN purchase_price_kurus INTEGER NOT NULL DEFAULT 0',
          );
          await db.execute(
            'ALTER TABLE stock_entries ADD COLUMN vat_rate INTEGER NOT NULL DEFAULT 1',
          );
          await db.execute(
            'ALTER TABLE sale_items ADD COLUMN vat_rate INTEGER NOT NULL DEFAULT 1',
          );
          await db.execute(
            'ALTER TABLE sale_items ADD COLUMN vat_kurus INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldV < 7) {
          await db.execute(
            "ALTER TABLE receipts ADD COLUMN doc_type TEXT NOT NULL DEFAULT 'receipt'",
          );
        }
        if (oldV < 8) {
          await _createStockAdjustmentsTable(db);
        }
        if (oldV < 9) {
          await db.execute('ALTER TABLE products ADD COLUMN updated_at TEXT');
          await db.execute('ALTER TABLE products ADD COLUMN is_dirty INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE receipts ADD COLUMN is_dirty INTEGER NOT NULL DEFAULT 0');
          await db.execute(
            'ALTER TABLE stock_entries ADD COLUMN is_dirty INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldV < 10) {
          await db.execute('ALTER TABLE receipts ADD COLUMN photo_local_path TEXT');
          await db.execute('ALTER TABLE receipts ADD COLUMN photo_url TEXT');
        }
        if (oldV < 11) {
          await db.execute('ALTER TABLE sales ADD COLUMN is_cancelled INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE sales ADD COLUMN cancelled_at TEXT');
          await db.execute('ALTER TABLE sales ADD COLUMN is_dirty INTEGER NOT NULL DEFAULT 0');
        }
        if (oldV < 12) {
          await db.execute('ALTER TABLE stock_entries ADD COLUMN expiry_date TEXT');
        }
        if (oldV < 13) {
          await db.execute(
            'ALTER TABLE sale_items ADD COLUMN returned_quantity INTEGER NOT NULL DEFAULT 0',
          );
          await db.execute(
            'ALTER TABLE sale_items ADD COLUMN is_dirty INTEGER NOT NULL DEFAULT 0',
          );
          await db.execute('''
            UPDATE sale_items
               SET returned_quantity = quantity
             WHERE sale_id IN (SELECT id FROM sales WHERE is_cancelled = 1)
          ''');
        }
        if (oldV < 14) {
          await _createExpensesTable(db);
        }
        if (oldV < 15) {
          await db.execute(
            'ALTER TABLE receipts ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0',
          );
        }
      },
    );
    return AppDatabase._(db);
  }

  static Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE products (
        barcode TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        selling_price_kurus INTEGER NOT NULL DEFAULT 0,
        purchase_price_kurus INTEGER NOT NULL DEFAULT 0,
        current_stock INTEGER NOT NULL DEFAULT 0,
        pack_size INTEGER,
        vat_rate INTEGER NOT NULL DEFAULT 1,
        is_weighted INTEGER NOT NULL DEFAULT 0,
        is_active INTEGER NOT NULL DEFAULT 1,
        updated_at TEXT,
        is_dirty INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute('CREATE INDEX idx_products_name ON products(name COLLATE NOCASE)');

    await db.execute('''
      CREATE TABLE receipts (
        id TEXT PRIMARY KEY,
        supplier_name TEXT NOT NULL,
        receipt_no TEXT,
        receipt_date TEXT NOT NULL,
        total_amount_kurus INTEGER NOT NULL,
        doc_type TEXT NOT NULL DEFAULT 'receipt',
        photo_local_path TEXT,
        photo_url TEXT,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        is_dirty INTEGER NOT NULL DEFAULT 0
      )''');

    await db.execute('''
      CREATE TABLE stock_entries (
        id TEXT PRIMARY KEY,
        receipt_id TEXT NOT NULL REFERENCES receipts(id),
        barcode TEXT NOT NULL REFERENCES products(barcode),
        quantity INTEGER NOT NULL,
        unit_purchase_price_kurus INTEGER NOT NULL,
        vat_rate INTEGER NOT NULL DEFAULT 1,
        expiry_date TEXT,
        is_dirty INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute('CREATE INDEX idx_entries_barcode ON stock_entries(barcode)');
    await db.execute('CREATE INDEX idx_entries_receipt ON stock_entries(receipt_id)');
    await _createAppState(db);
    await _createSalesTables(db);
    await _createStockAdjustmentsTable(db);
    await _createExpensesTable(db);
  }

  static Future<void> _createExpensesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS expenses (
        id TEXT PRIMARY KEY,
        expense_date TEXT NOT NULL,
        category TEXT NOT NULL,
        amount_kurus INTEGER NOT NULL,
        payment_method TEXT NOT NULL DEFAULT 'cash',
        note TEXT,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        is_dirty INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_expenses_date ON expenses(expense_date)',
    );
  }

  static Future<void> _createStockAdjustmentsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS stock_adjustments (
        id TEXT PRIMARY KEY,
        barcode TEXT NOT NULL REFERENCES products(barcode),
        delta INTEGER NOT NULL,
        reason TEXT NOT NULL DEFAULT 'opening',
        created_at TEXT NOT NULL
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_stock_adjustments_barcode ON stock_adjustments(barcode)',
    );
  }

  static Future<void> _createSalesTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales (
        id TEXT PRIMARY KEY,
        sale_date TEXT NOT NULL,
        payment_method TEXT NOT NULL,
        subtotal_kurus INTEGER NOT NULL,
        final_total_kurus INTEGER NOT NULL,
        price_adjustment_kurus INTEGER NOT NULL DEFAULT 0,
        is_cancelled INTEGER NOT NULL DEFAULT 0,
        cancelled_at TEXT,
        is_dirty INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_sales_date ON sales(sale_date)');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sale_items (
        id TEXT PRIMARY KEY,
        sale_id TEXT NOT NULL REFERENCES sales(id) ON DELETE CASCADE,
        barcode TEXT NOT NULL REFERENCES products(barcode),
        quantity INTEGER NOT NULL,
        is_weighted INTEGER NOT NULL DEFAULT 0,
        unit_price_kurus INTEGER NOT NULL,
        line_total_kurus INTEGER NOT NULL,
        vat_rate INTEGER NOT NULL DEFAULT 1,
        vat_kurus INTEGER NOT NULL DEFAULT 0,
        returned_quantity INTEGER NOT NULL DEFAULT 0,
        is_dirty INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_sale_items_sale ON sale_items(sale_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_sale_items_barcode ON sale_items(barcode)');
  }

  /// Basit anahtar/değer tablosu (yarım kalan taslak fiş vb. için).
  static Future<void> _createAppState(Database db) => db.execute('''
      CREATE TABLE IF NOT EXISTS app_state (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )''');

  Future<void> close() => db.close();
}
