import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class AppDatabase {
  AppDatabase._(this.db);
  final Database db;

  static const _version = 16;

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
          await _addColumnIfMissing(
            db,
            'products',
            'is_weighted',
            'INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldV < 4) await _createSalesTables(db);
        if (oldV < 5) {
          await _addColumnIfMissing(
            db,
            'products',
            'vat_rate',
            'INTEGER NOT NULL DEFAULT 1',
          );
        }
        if (oldV < 6) {
          await _addColumnIfMissing(
            db,
            'products',
            'purchase_price_kurus',
            'INTEGER NOT NULL DEFAULT 0',
          );
          await _addColumnIfMissing(
            db,
            'stock_entries',
            'vat_rate',
            'INTEGER NOT NULL DEFAULT 1',
          );
          await _addColumnIfMissing(
            db,
            'sale_items',
            'vat_rate',
            'INTEGER NOT NULL DEFAULT 1',
          );
          await _addColumnIfMissing(
            db,
            'sale_items',
            'vat_kurus',
            'INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldV < 7) {
          await _addColumnIfMissing(
            db,
            'receipts',
            'doc_type',
            "TEXT NOT NULL DEFAULT 'receipt'",
          );
        }
        if (oldV < 8) {
          await _createStockAdjustmentsTable(db);
        }
        if (oldV < 9) {
          await _addColumnIfMissing(db, 'products', 'updated_at', 'TEXT');
          await _addColumnIfMissing(db, 'products', 'is_dirty', 'INTEGER NOT NULL DEFAULT 0');
          await _addColumnIfMissing(db, 'receipts', 'is_dirty', 'INTEGER NOT NULL DEFAULT 0');
          await _addColumnIfMissing(
            db,
            'stock_entries',
            'is_dirty',
            'INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldV < 10) {
          await _addColumnIfMissing(db, 'receipts', 'photo_local_path', 'TEXT');
          await _addColumnIfMissing(db, 'receipts', 'photo_url', 'TEXT');
        }
        if (oldV < 11) {
          await _addColumnIfMissing(db, 'sales', 'is_cancelled', 'INTEGER NOT NULL DEFAULT 0');
          await _addColumnIfMissing(db, 'sales', 'cancelled_at', 'TEXT');
          await _addColumnIfMissing(db, 'sales', 'is_dirty', 'INTEGER NOT NULL DEFAULT 0');
        }
        if (oldV < 12) {
          await _addColumnIfMissing(db, 'stock_entries', 'expiry_date', 'TEXT');
        }
        if (oldV < 13) {
          await _addColumnIfMissing(
            db,
            'sale_items',
            'returned_quantity',
            'INTEGER NOT NULL DEFAULT 0',
          );
          await _addColumnIfMissing(
            db,
            'sale_items',
            'is_dirty',
            'INTEGER NOT NULL DEFAULT 0',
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
          await _addColumnIfMissing(
            db,
            'receipts',
            'is_deleted',
            'INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldV < 16) {
          await _addColumnIfMissing(
            db,
            'sales',
            'cash_amount_kurus',
            'INTEGER NOT NULL DEFAULT 0',
          );
          await _addColumnIfMissing(
            db,
            'sales',
            'card_amount_kurus',
            'INTEGER NOT NULL DEFAULT 0',
          );
          await db.execute('''
            UPDATE sales
               SET cash_amount_kurus = CASE WHEN payment_method = 'cash' THEN final_total_kurus ELSE 0 END,
                   card_amount_kurus = CASE WHEN payment_method = 'card' THEN final_total_kurus ELSE 0 END
             WHERE cash_amount_kurus = 0 AND card_amount_kurus = 0 AND final_total_kurus > 0
          ''');
        }
      },
    );
    return AppDatabase._(db);
  }

  /// Eski şemalardan yükseltirken sütun zaten oluşturulduysa `duplicate column name`
  /// hatasını önlemek için önce `PRAGMA table_info` ile kontrol eder.
  static Future<void> _addColumnIfMissing(
    Database db,
    String table,
    String column,
    String definition,
  ) async {
    final columns = await db.rawQuery('PRAGMA table_info($table)');
    final exists = columns.any((c) => c['name'] == column);
    if (!exists) {
      await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
    }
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
        cash_amount_kurus INTEGER NOT NULL DEFAULT 0,
        card_amount_kurus INTEGER NOT NULL DEFAULT 0,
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
