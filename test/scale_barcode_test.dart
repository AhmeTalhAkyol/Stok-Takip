import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/core/scale_barcode.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/domain/models.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('ScaleBarcode', () {
    test('gerçek terazi etiketi (2701402010120) doğru çözülür', () {
      // BIBER SALCASI TATLI KG — 150,00 TL/Kg — 1,012 Kg — 151,80 TL
      final parsed = ScaleBarcode.tryParse('2701402010120');
      expect(parsed, isNotNull);
      expect(parsed!.prefix, '27');
      expect(parsed.plu, '01402');
      expect(parsed.productKey, '2701402');
      expect(parsed.weightGrams, 1012);
      expect(ScaleBarcode.lineTotalKurus(parsed.weightGrams, 15000), 15180);
      expect(ScaleBarcode.formatQuantity(parsed.weightGrams, isWeighted: true), '1,012 kg');
    });

    test('geçersiz kontrol hanesi veya normal EAN-13 null döner', () {
      expect(ScaleBarcode.tryParse('2701402010129'), isNull); // bozuk checksum
      expect(ScaleBarcode.tryParse('8690000000012'), isNull); // normal barkod
      expect(ScaleBarcode.tryParse('2701402'), isNull); // kısa
    });

    test('kg -> gram tam sayı ayrıştırma', () {
      expect(ScaleBarcode.parseKgToGrams('1,012'), 1012);
      expect(ScaleBarcode.parseKgToGrams('1.25'), 1250);
      expect(ScaleBarcode.parseKgToGrams('0,5'), 500);
      expect(ScaleBarcode.parseKgToGrams('2'), 2000);
      expect(ScaleBarcode.parseKgToGrams('1,2345'), isNull);
      expect(ScaleBarcode.parseKgToGrams('abc'), isNull);
    });
  });

  test('terazi etiketiyle arama 7 haneli tartılı ürünü bulur', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    final repo = ProductRepository(db);
    await repo.insert(const Product(
      barcode: '2701402',
      name: 'Biber Salçası Tatlı',
      sellingPriceKurus: 15000,
      currentStock: 5000, // 5,000 kg
      isWeighted: true,
    ));

    final results = await repo.listAll(query: '2701402010120');
    expect(results.length, 1);
    expect(results.single.product.barcode, '2701402');
    expect(results.single.product.isWeighted, true);
  });
}
