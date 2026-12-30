import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/role_controller.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/product_transfer_service.dart';
import 'package:stok_takip/data/receipt_repository.dart';
import 'package:stok_takip/data/supabase_auth_service.dart';
import 'package:stok_takip/data/supabase_sync_service.dart';
import 'package:stok_takip/domain/models.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late AppDatabase db;
  late ProductRepository products;
  late ReceiptRepository receipts;

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    products = ProductRepository(db);
    receipts = ReceiptRepository(db);
  });

  tearDown(() => db.close());

  test('ayarlar yerel app_state tablosunda saklanır', () async {
    final sync = SupabaseSyncService(db);
    expect((await sync.loadConfig()).isConfigured, false);

    await sync.saveConfig(const SupabaseConfig(
      url: 'https://demo.supabase.co/',
      anonKey: 'test-anon-key',
      autoSync: false,
    ));
    final loaded = await sync.loadConfig();
    expect(loaded.isConfigured, true);
    expect(loaded.autoSync, false);
    expect(loaded.normalizedUrl, 'https://demo.supabase.co');
  });

  test('syncAll current_stock alanını ezmeden gönderir ve ignore-duplicates kullanır', () async {
    await products.insert(const Product(barcode: '0012345', name: 'Yerel Ürün', sellingPriceKurus: 1500));
    await receipts.confirmReceipt(
      Receipt(
        id: '11111111-1111-4111-8111-111111111111',
        supplierName: 'Tedarikçi A',
        receiptDate: DateTime(2026, 6, 1),
        totalAmountKurus: 10000,
      ),
      [
        const StockEntry(
          id: '22222222-2222-4222-8222-222222222222',
          receiptId: '11111111-1111-4111-8111-111111111111',
          barcode: '0012345',
          quantity: 10,
          unitPurchasePriceKurus: 1000,
        ),
      ],
    );

    final postedTables = <String>[];
    final prefers = <String, String?>{};
    List<dynamic>? sentProducts;

    final mockClient = MockClient((request) async {
      expect(request.headers['apikey'], 'anon-123');
      if (request.method == 'POST') {
        postedTables.add(request.url.path);
        prefers[request.url.path] = request.headers['Prefer'];
        if (request.url.path.endsWith('/products')) {
          sentProducts = jsonDecode(request.body) as List<dynamic>;
        }
        return http.Response('', 201);
      }
      if (request.method == 'GET' && request.url.path.endsWith('/products')) {
        // Bulut başka bir telefondan gelen +12 stoğu da içeriyor (toplam 22)
        return http.Response(
          jsonEncode([
            {
              'barcode': '0012345',
              'name': 'Yerel Ürün',
              'selling_price_kurus': 1500,
              'current_stock': 22,
              'pack_size': null,
              'is_active': true,
            },
            {
              'barcode': '0099999',
              'name': 'Bulut Ürünü',
              'selling_price_kurus': 4250,
              'current_stock': 5,
              'pack_size': 12,
              'is_active': true,
            },
          ]),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.method == 'GET' && request.url.path.endsWith('/receipts')) {
        return http.Response(jsonEncode([]), 200);
      }
      if (request.method == 'GET' && request.url.path.endsWith('/stock_entries')) {
        return http.Response(jsonEncode([]), 200);
      }
      return http.Response('not found', 404);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    const cfg = SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123');
    final result = await sync.syncAll(cfg);

    expect(postedTables, ['/rest/v1/products', '/rest/v1/receipts', '/rest/v1/stock_entries']);
    expect(prefers['/rest/v1/products'], contains('merge-duplicates'));
    expect(prefers['/rest/v1/receipts'], contains('ignore-duplicates'));
    expect(prefers['/rest/v1/stock_entries'], contains('ignore-duplicates'));
    // Çoklu cihaz güvenliği: products gönderiminde current_stock alanı yer almamalı.
    expect((sentProducts!.single as Map).containsKey('current_stock'), false);

    expect(result.pushedProducts, 1);
    expect(result.pulledProducts, 2);

    // Buluttaki toplam stok (22) yerel ürüne yansımalı.
    expect((await products.getByBarcode('0012345'))!.currentStock, 22);
    expect((await products.getByBarcode('0099999'))!.name, 'Bulut Ürünü');
  });

  test('tryAutoSync yapılandırılmamışsa veya internet yoksa sessizce null döner', () async {
    final failingClient = MockClient((_) async => throw Exception('offline'));
    final sync = SupabaseSyncService(db, client: failingClient);

    expect(await sync.tryAutoSync(), isNull);

    await sync.saveConfig(const SupabaseConfig(
      url: 'https://demo.supabase.co',
      anonKey: 'anon-123',
      autoSync: true,
    ));
    expect(await sync.tryAutoSync(), isNull);
  });

  test('syncAll pack_size <= 0 değerini null gönderir ve UTC satış tarihlerini yerel saate çevirir',
      () async {
    await db.db.insert('products', {
      'barcode': '0012345',
      'name': 'Test Ürün',
      'selling_price_kurus': 1000,
      'current_stock': 5,
      'pack_size': 0,
      'vat_rate': 1,
      'is_weighted': 0,
      'is_active': 1,
    });

    List<dynamic>? sentProducts;
    final utcSaleTime = DateTime.utc(2026, 12, 23, 22, 30);

    final mockClient = MockClient((request) async {
      if (request.method == 'POST') {
        if (request.url.path.endsWith('/products')) {
          sentProducts = jsonDecode(request.body) as List<dynamic>;
        }
        return http.Response('', 201);
      }
      if (request.method == 'GET' && request.url.path.endsWith('/products')) {
        return http.Response(
          jsonEncode([
            {
              'barcode': '0012345',
              'name': 'Test Ürün',
              'selling_price_kurus': 1000,
              'current_stock': 5,
              'pack_size': null,
              'vat_rate': 1,
              'is_weighted': false,
              'is_active': true,
            },
          ]),
          200,
        );
      }
      if (request.method == 'GET' && request.url.path.endsWith('/sales')) {
        return http.Response(
          jsonEncode([
            {
              'id': '33333333-3333-4333-8333-333333333333',
              'sale_date': '2026-12-23T22:30:00+00:00',
              'payment_method': 'cash',
              'subtotal_kurus': 1000,
              'final_total_kurus': 1000,
              'price_adjustment_kurus': 0,
            },
          ]),
          200,
        );
      }
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    await sync.syncAll(const SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123'));

    expect((sentProducts!.single as Map)['pack_size'], isNull);

    final savedSales = await db.db.query('sales');
    expect(savedSales.length, 1);
    final savedDate = DateTime.parse(savedSales.first['sale_date'] as String);
    expect(savedDate.isUtc, false);
    expect(savedDate.toUtc(), utcSaleTime);
  });

  test('pullOnly 1000 satırdan fazla ürünü Range sayfalama ile eksiksiz çeker', () async {
    final rangesSeen = <String?>[];
    final totalProducts = 1250;
    final allRemote = List.generate(
      totalProducts,
      (i) => {
        'barcode': i.toString().padLeft(7, '0'),
        'name': 'Ürün $i',
        'selling_price_kurus': 1000 + i,
        'current_stock': 1,
        'pack_size': null,
        'vat_rate': 1,
        'is_weighted': false,
        'is_active': true,
      },
    );

    final mockClient = MockClient((request) async {
      if (request.method == 'GET' && request.url.path.endsWith('/products')) {
        final range = request.headers['Range'];
        rangesSeen.add(range);
        final parts = range!.split('-').map(int.parse).toList();
        final start = parts[0];
        final end = parts[1];
        if (start >= allRemote.length) {
          return http.Response('', 416);
        }
        final sliceEnd = (end + 1 > allRemote.length) ? allRemote.length : end + 1;
        return http.Response(jsonEncode(allRemote.sublist(start, sliceEnd)), 206);
      }
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    final res = await sync.pullOnly(
      const SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123'),
    );

    expect(rangesSeen, ['0-999', '1000-1999']);
    expect(res.pulledProducts, totalProducts);
    expect((await products.getByBarcode('0001249'))!.name, 'Ürün 1249');
  });

  test('içe aktarılan ve yetim açılış stokları stock_adjustments ile buluta gider ve kaybolmaz',
      () async {
    final transfer = ProductTransferService(db);
    // 1) İçe aktarma yoluyla 15 stoklu yeni ürün
    await transfer.applyImport(
      const ProductImportPlan(
        products: [
          Product(
            barcode: '8690001111111',
            name: 'Excel Ürünü',
            sellingPriceKurus: 2500,
            currentStock: 15,
          ),
        ],
        errors: [],
      ),
      conflictMode: ImportConflictMode.skipExisting,
    );
    // 2) Doğrudan tabloda bulunan (sync öncesi) 7 stoklu yetim ürün
    await products.insert(const Product(
      barcode: '8690002222222',
      name: 'Eski Açılış Ürünü',
      sellingPriceKurus: 1000,
      currentStock: 7,
    ));

    // Mock bulut durumu (Supabase trigger davranışını simüle eder)
    final remoteProducts = <String, Map<String, dynamic>>{};
    final remoteAdjustments = <String, Map<String, dynamic>>{};

    final mockClient = MockClient((request) async {
      if (request.method == 'POST') {
        final rows = (jsonDecode(request.body) as List).cast<Map<String, dynamic>>();
        if (request.url.path.endsWith('/products')) {
          for (final r in rows) {
            final b = r['barcode'] as String;
            final existingStock = (remoteProducts[b]?['current_stock'] as int?) ?? 0;
            remoteProducts[b] = {...r, 'current_stock': existingStock};
          }
        } else if (request.url.path.endsWith('/stock_adjustments')) {
          for (final a in rows) {
            final id = a['id'] as String;
            if (!remoteAdjustments.containsKey(id)) {
              remoteAdjustments[id] = a;
              final b = a['barcode'] as String;
              remoteProducts[b]!['current_stock'] =
                  (remoteProducts[b]!['current_stock'] as int) + (a['delta'] as int);
            }
          }
        }
        return http.Response('', 201);
      }
      if (request.method == 'GET' && request.url.path.endsWith('/products')) {
        return http.Response(
          jsonEncode(remoteProducts.values.toList()),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.method == 'GET' && request.url.path.endsWith('/stock_adjustments')) {
        return http.Response(
          jsonEncode(remoteAdjustments.values.toList()),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    const cfg = SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123');

    // 1. sync: her iki ürünün stoğu buluta aktarılır ve yerelde korunur
    await sync.syncAll(cfg);
    expect((await products.getByBarcode('8690001111111'))!.currentStock, 15);
    expect((await products.getByBarcode('8690002222222'))!.currentStock, 7);
    expect(remoteAdjustments.length, 2);

    // 2. sync: mükerrer adjustment oluşturulmamalı ve stoklar değişmemeli
    await sync.syncAll(cfg);
    expect((await products.getByBarcode('8690001111111'))!.currentStock, 15);
    expect((await products.getByBarcode('8690002222222'))!.currentStock, 7);
    expect(remoteAdjustments.length, 2);
  });

  test('çoklu cihaz çakışma koruması: düzenlenmeyen ürünler tekrar push edilip bulutu ezmez',
      () async {
    var productPushCount = 0;
    var remotePrice = 1000;

    final mockClient = MockClient((request) async {
      if (request.method == 'POST' && request.url.path.endsWith('/products')) {
        productPushCount++;
        final rows = (jsonDecode(request.body) as List).cast<Map<String, dynamic>>();
        remotePrice = rows.single['selling_price_kurus'] as int;
        return http.Response('', 201);
      }
      if (request.method == 'GET' && request.url.path.endsWith('/products')) {
        return http.Response(
          jsonEncode([
            {
              'barcode': '001',
              'name': 'Ürün 1',
              'selling_price_kurus': remotePrice,
              'purchase_price_kurus': 500,
              'current_stock': 0,
              'pack_size': null,
              'vat_rate': 1,
              'is_weighted': false,
              'is_active': true,
              'updated_at': '2026-12-24T20:00:00Z',
            },
          ]),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    const cfg = SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123');

    // 1. sync: buluttan ürün çekilir (is_dirty = 0)
    await sync.syncAll(cfg);
    expect(productPushCount, 0);
    expect((await products.getByBarcode('001'))!.sellingPriceKurus, 1000);

    // Başka cihaz bulutta fiyatı 1500 yaptı
    remotePrice = 1500;

    // 2. sync: yerel cihaz ürünü düzenlemediği için push etmez, 1500'ü temizce alır
    await sync.syncAll(cfg);
    expect(productPushCount, 0);
    expect((await products.getByBarcode('001'))!.sellingPriceKurus, 1500);

    // Şimdi yerel cihaz fiyatı 1800'e günceller -> is_dirty = 1 -> push edilir
    await products.update(const Product(barcode: '001', name: 'Ürün 1', sellingPriceKurus: 1800));
    await sync.syncAll(cfg);
    expect(productPushCount, 1);
    expect(remotePrice, 1800);
  });

  test('onaylanan fiş satırı düzeltilince stok farkı atomik yansır ve dirty satır merge-push edilir',
      () async {
    await products.insert(const Product(barcode: '001', name: 'Süt', sellingPriceKurus: 3000));
    await receipts.confirmReceipt(
      Receipt(
        id: '11111111-1111-4111-8111-111111111111',
        supplierName: 'Tedarikçi',
        receiptDate: DateTime(2026, 12, 24),
        totalAmountKurus: 10000,
      ),
      const [
        StockEntry(
          id: '22222222-2222-4222-8222-222222222222',
          receiptId: '11111111-1111-4111-8111-111111111111',
          barcode: '001',
          quantity: 10,
          unitPurchasePriceKurus: 1000,
        ),
      ],
    );
    expect((await products.getByBarcode('001'))!.currentStock, 10);

    // Adedi 10 -> 7 olarak düzelt (-3 stok farkı)
    await receipts.updateEntry(const StockEntry(
      id: '22222222-2222-4222-8222-222222222222',
      receiptId: '11111111-1111-4111-8111-111111111111',
      barcode: '001',
      quantity: 7,
      unitPurchasePriceKurus: 1100,
    ));
    expect((await products.getByBarcode('001'))!.currentStock, 7);

    // Başlık düzeltme
    await receipts.updateReceiptHeader(Receipt(
      id: '11111111-1111-4111-8111-111111111111',
      supplierName: 'Tedarikçi Yeni',
      receiptNo: 'F-99',
      receiptDate: DateTime(2026, 12, 24),
      totalAmountKurus: 7700,
    ));
    final summary = await receipts.getSummaryById('11111111-1111-4111-8111-111111111111');
    expect(summary!.receipt.supplierName, 'Tedarikçi Yeni');
    expect(summary.computedTotalKurus, 7700);
    expect(summary.differenceKurus, 0);
  });

  test('opsiyonel tablolarda 500/ağ hatası yutulmaz; sync iptal olur ve sahte stok düzeltmesi oluşmaz',
      () async {
    final mockClient = MockClient((request) async {
      if (request.method == 'GET' && request.url.path.endsWith('/sales')) {
        return http.Response('internal server error', 500);
      }
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    const cfg = SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123');
    await expectLater(sync.pullOnly(cfg), throwsException);
  });

  test('fiş fotoğrafı yüklenince önbellek kırıcı ?v= parametresiyle URL kaydedilir', () async {
    final tempDir = await Directory.systemTemp.createTemp('stok_takip_photo_test_');
    addTearDown(() => tempDir.delete(recursive: true));
    final photoFile = File('${tempDir.path}/receipt.jpg');
    await photoFile.writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);

    await products.insert(const Product(barcode: '001', name: 'Süt', sellingPriceKurus: 3000));
    await receipts.confirmReceipt(
      Receipt(
        id: '11111111-1111-4111-8111-111111111111',
        supplierName: 'Tedarikçi',
        receiptDate: DateTime(2026, 12, 24),
        totalAmountKurus: 1000,
        photoLocalPath: photoFile.path,
      ),
      const [
        StockEntry(
          id: '22222222-2222-4222-8222-222222222222',
          receiptId: '11111111-1111-4111-8111-111111111111',
          barcode: '001',
          quantity: 1,
          unitPurchasePriceKurus: 1000,
        ),
      ],
    );

    String? pushedPhotoUrl;
    final mockClient = MockClient((request) async {
      if (request.method == 'POST' && request.url.path.contains('/storage/v1/object/receipt-photos/')) {
        return http.Response('{"Key":"receipt-photos/11111111-1111-4111-8111-111111111111.jpg"}', 200);
      }
      if (request.method == 'POST' && request.url.path.endsWith('/receipts')) {
        final rows = (jsonDecode(request.body) as List).cast<Map<String, dynamic>>();
        pushedPhotoUrl = rows.single['photo_url'] as String?;
        return http.Response('', 201);
      }
      if (request.method == 'POST') return http.Response('', 201);
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    await sync.syncAll(const SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123'));

    expect(
      pushedPhotoUrl,
      matches(
        RegExp(
          r'^https://demo\.supabase\.co/storage/v1/object/public/receipt-photos/11111111-1111-4111-8111-111111111111\.jpg\?v=\d+$',
        ),
      ),
    );
  });

  test('_pull ON CONFLICT DO UPDATE kullanır; sales güncellenince dirty sale_items cascade ile silinmez',
      () async {
    await products.insert(const Product(barcode: '001', name: 'Süt', sellingPriceKurus: 3000));
    await db.db.insert('sales', {
      'id': 'sale-1',
      'sale_date': DateTime(2026, 12, 25, 10, 0).toIso8601String(),
      'payment_method': 'cash',
      'subtotal_kurus': 6000,
      'final_total_kurus': 6000,
      'price_adjustment_kurus': 0,
      'is_cancelled': 0,
      'is_dirty': 0,
    });
    await db.db.insert('sale_items', {
      'id': 'item-1',
      'sale_id': 'sale-1',
      'barcode': '001',
      'quantity': 2,
      'is_weighted': 0,
      'unit_price_kurus': 3000,
      'line_total_kurus': 6000,
      'vat_rate': 0,
      'vat_kurus': 0,
      'returned_quantity': 1, // yerelde henüz gönderilmemiş kısmi iade
      'is_dirty': 1,
    });

    final mockClient = MockClient((request) async {
      if (request.method == 'GET' && request.url.path.endsWith('/products')) {
        return http.Response(
          jsonEncode([
            {
              'barcode': '001',
              'name': 'Süt',
              'selling_price_kurus': 3000,
              'purchase_price_kurus': 0,
              'current_stock': 5,
              'pack_size': null,
              'vat_rate': 1,
              'is_weighted': false,
              'is_active': true,
            },
          ]),
          200,
        );
      }
      if (request.method == 'GET' && request.url.path.endsWith('/sales')) {
        return http.Response(
          jsonEncode([
            {
              'id': 'sale-1',
              'sale_date': '2026-12-25T10:00:00Z',
              'payment_method': 'cash',
              'subtotal_kurus': 6000,
              'final_total_kurus': 6000,
              'price_adjustment_kurus': 0,
              'is_cancelled': false,
              'cancelled_at': null,
            },
          ]),
          200,
        );
      }
      if (request.method == 'GET' && request.url.path.endsWith('/sale_items')) {
        return http.Response(
          jsonEncode([
            {
              'id': 'item-1',
              'sale_id': 'sale-1',
              'barcode': '001',
              'quantity': 2,
              'is_weighted': false,
              'unit_price_kurus': 3000,
              'line_total_kurus': 6000,
              'vat_rate': 0,
              'vat_kurus': 0,
              'returned_quantity': 0,
            },
          ]),
          200,
        );
      }
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    await sync.pullOnly(const SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123'));

    // ON DELETE CASCADE tetiklenmemiş olmalı ve yerel dirty kısmi iade korunmalı!
    final items = await db.db.query('sale_items', where: 'id = ?', whereArgs: ['item-1']);
    expect(items.length, 1);
    expect(items.first['returned_quantity'], 1);
    expect(items.first['is_dirty'], 1);
  });

  test('pullOnly bulutta artik olmayan temiz yerel urunu siler, yerel dirty urunu korur',
      () async {
    // Daha once buluttan gelmis (is_dirty = 0) iki urun + yerelde yeni eklenmis (is_dirty = 1) bir urun
    await db.db.insert('products', {
      'barcode': 'KEEP-1',
      'name': 'Bulutta Kalan',
      'selling_price_kurus': 1000,
      'current_stock': 5,
      'is_active': 1,
      'is_dirty': 0,
    });
    await db.db.insert('products', {
      'barcode': 'DELETED-REMOTE',
      'name': 'Supabase Den Silinen',
      'selling_price_kurus': 2000,
      'current_stock': 0,
      'is_active': 1,
      'is_dirty': 0,
    });
    await products.insert(const Product(
      barcode: 'NEW-LOCAL',
      name: 'Yeni Yerel Urun',
      sellingPriceKurus: 3000,
    ));

    final mockClient = MockClient((request) async {
      if (request.method == 'GET' && request.url.path.endsWith('/products')) {
        return http.Response(
          jsonEncode([
            {
              'barcode': 'KEEP-1',
              'name': 'Bulutta Kalan',
              'selling_price_kurus': 1000,
              'current_stock': 5,
              'is_active': true,
            },
          ]),
          200,
        );
      }
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    await sync.pullOnly(const SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123'));

    expect(await products.getByBarcode('KEEP-1'), isNotNull);
    expect(await products.getByBarcode('DELETED-REMOTE'), isNull);
    expect(await products.getByBarcode('NEW-LOCAL'), isNotNull);
  });

  test('barkod degistirilince eski barkod buluta is_active=false olarak gonderilir', () async {
    await db.db.insert('products', {
      'barcode': 'HP-OLD',
      'name': 'H.P KREM',
      'selling_price_kurus': 10000,
      'current_stock': 4,
      'is_active': 1,
      'is_dirty': 0,
      'updated_at': '2026-12-20T00:00:00Z',
    });

    await products.update(
      const Product(
        barcode: 'HP-NEW',
        name: 'H.P KREM',
        sellingPriceKurus: 10000,
      ),
      oldBarcode: 'HP-OLD',
    );

    final postedProducts = <Map<String, dynamic>>[];
    final mockClient = MockClient((request) async {
      if (request.method == 'POST') {
        if (request.url.path.endsWith('/products')) {
          final list = jsonDecode(request.body) as List<dynamic>;
          postedProducts.addAll(list.cast<Map<String, dynamic>>());
        }
        return http.Response('', 201);
      }
      if (request.method == 'GET' && request.url.path.endsWith('/products')) {
        return http.Response(
          jsonEncode([
            {
              'barcode': 'HP-OLD',
              'name': 'H.P KREM',
              'selling_price_kurus': 10000,
              'current_stock': 0,
              'is_active': false,
            },
            {
              'barcode': 'HP-NEW',
              'name': 'H.P KREM',
              'selling_price_kurus': 10000,
              'current_stock': 4,
              'is_active': true,
            },
          ]),
          200,
        );
      }
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    await sync.syncAll(const SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123'));

    final oldSent = postedProducts.firstWhere((p) => p['barcode'] == 'HP-OLD');
    final newSent = postedProducts.firstWhere((p) => p['barcode'] == 'HP-NEW');
    expect(oldSent['is_active'], isFalse);
    expect(newSent['is_active'], isTrue);

    final activeList = await products.listAll();
    expect(activeList.map((e) => e.product.barcode), ['HP-NEW']);
  });

  test('_push eksik expenses tablosunda (404/PGRST205) senkronu bozmaz', () async {
    await db.db.insert('expenses', {
      'id': 'exp-1',
      'expense_date': DateTime(2026, 12, 25).toIso8601String(),
      'category': 'Kira',
      'amount_kurus': 150000,
      'payment_method': 'cash',
      'is_deleted': 0,
      'is_dirty': 1,
    });

    final mockClient = MockClient((request) async {
      if (request.url.path.endsWith('/expenses')) {
        return http.Response('{"code":"PGRST205","message":"table not found"}', 404);
      }
      if (request.method == 'POST') return http.Response('', 201);
      return http.Response(jsonEncode([]), 200);
    });

    final sync = SupabaseSyncService(db, client: mockClient);
    await sync.syncAll(const SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123'));
    expect(sync.lastSyncError, isNull);
  });

  test('kasiyer senkronundan sonra admin girisi/yukseltmesi sahte opening stok duzeltmesi uretmez',
      () async {
    var currentRole = 'cashier';
    var remoteStock = 50;
    final postedAdjustments = <Map<String, dynamic>>[];

    final mockClient = MockClient((request) async {
      if (request.url.path.endsWith('/auth/v1/token')) {
        return http.Response(
          jsonEncode({
            'access_token': 'jwt-token',
            'refresh_token': 'ref-token',
            'expires_in': 3600,
            'user': {'id': 'uid-1'},
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/rest/v1/user_roles')) {
        return http.Response(jsonEncode([{'role': currentRole}]), 200);
      }
      if (request.method == 'POST') {
        if (request.url.path.endsWith('/stock_adjustments')) {
          final rows = (jsonDecode(request.body) as List).cast<Map<String, dynamic>>();
          postedAdjustments.addAll(rows);
          for (final r in rows) {
            remoteStock += (r['delta'] as num).toInt();
          }
        }
        return http.Response('', 201);
      }
      if (request.method == 'GET' && request.url.path.endsWith('/products')) {
        return http.Response(
          jsonEncode([
            {
              'barcode': '8690001234567',
              'name': 'Zeytinyagi',
              'selling_price_kurus': 25000,
              'purchase_price_kurus': 18000,
              'current_stock': remoteStock,
              'pack_size': null,
              'vat_rate': 1,
              'is_weighted': false,
              'is_active': true,
              'updated_at': '2026-12-25T10:00:00Z',
            },
          ]),
          200,
        );
      }
      if (request.method == 'GET' && request.url.path.endsWith('/receipts')) {
        return http.Response(
          jsonEncode([
            {
              'id': '11111111-1111-4111-8111-111111111111',
              'supplier_name': 'Tedarikci',
              'receipt_no': 'F-1',
              'receipt_date': '2026-12-25T09:00:00Z',
              'total_amount_kurus': 900000,
              'doc_type': 'receipt',
              'photo_url': null,
              'is_deleted': false,
            },
          ]),
          200,
        );
      }
      if (request.method == 'GET' && request.url.path.endsWith('/stock_entries')) {
        return http.Response(
          jsonEncode([
            {
              'id': '22222222-2222-4222-8222-222222222222',
              'receipt_id': '11111111-1111-4111-8111-111111111111',
              'barcode': '8690001234567',
              'quantity': 50,
              'unit_purchase_price_kurus': 18000,
              'vat_rate': 1,
              'expiry_date': null,
            },
          ]),
          200,
        );
      }
      return http.Response(jsonEncode([]), 200);
    });

    final roleCtrl = RoleController();
    final auth = SupabaseAuthService(db, roleController: roleCtrl, client: mockClient);
    final sync = SupabaseSyncService(db, client: mockClient, authService: auth);
    const cfg = SupabaseConfig(url: 'https://demo.supabase.co', anonKey: 'anon-123');

    // 1) Kasiyer olarak giris yapip senkronize et: urunler (stok=50) gelir, stock_entries gelmez.
    await auth.signIn(cfg, username: 'kasa1', password: 'password123');
    await sync.syncAll(cfg);
    expect((await products.getByBarcode('8690001234567'))!.currentStock, 50);
    expect((await db.db.query('stock_entries')).isEmpty, isTrue);

    // 2) Kullanici admin'e yukseltilir (veya ayni cihazda admin girer) ve sync oncesi urun adini duzenler.
    currentRole = 'admin';
    await products.update(const Product(
      barcode: '8690001234567',
      name: 'Zeytinyagi 1L',
      sellingPriceKurus: 25000,
      purchasePriceKurus: 18000,
    ));

    // 3) Admin senkronu calistiginda sahte +50 opening adjustment uretilmemeli, stok 50 kalmali!
    await sync.syncAll(cfg);
    expect(postedAdjustments, isEmpty);
    expect(remoteStock, 50);
    expect((await products.getByBarcode('8690001234567'))!.currentStock, 50);
    expect((await db.db.query('stock_entries')).length, 1);
  });
}
