import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class AppDatabase {
  AppDatabase._(this.db);
  final Database db;

  static const _version = 2;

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
        current_stock INTEGER NOT NULL DEFAULT 0,
        pack_size INTEGER,
        is_active INTEGER NOT NULL DEFAULT 1
      )''');
    await db.execute('CREATE INDEX idx_products_name ON products(name COLLATE NOCASE)');

    await db.execute('''
      CREATE TABLE receipts (
        id TEXT PRIMARY KEY,
        supplier_name TEXT NOT NULL,
        receipt_no TEXT,
        receipt_date TEXT NOT NULL,
        total_amount_kurus INTEGER NOT NULL
      )''');

    await db.execute('''
      CREATE TABLE stock_entries (
        id TEXT PRIMARY KEY,
        receipt_id TEXT NOT NULL REFERENCES receipts(id),
        barcode TEXT NOT NULL REFERENCES products(barcode),
        quantity INTEGER NOT NULL,
        unit_purchase_price_kurus INTEGER NOT NULL
      )''');
    await db.execute('CREATE INDEX idx_entries_barcode ON stock_entries(barcode)');
    await db.execute('CREATE INDEX idx_entries_receipt ON stock_entries(receipt_id)');
    await _createAppState(db);
  }

  /// Basit anahtar/değer tablosu (yarım kalan taslak fiş vb. için).
  static Future<void> _createAppState(Database db) => db.execute('''
      CREATE TABLE IF NOT EXISTS app_state (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )''');

  Future<void> close() => db.close();
}
