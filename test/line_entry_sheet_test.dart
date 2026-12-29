import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/receipt/line_entry_sheet.dart';
import 'package:stok_takip/features/receipt/receipt_draft.dart';

Future<LineEntryResult?> _open(
  WidgetTester tester, {
  String barcode = '0012345',
  Product? product,
  LastPurchase? last,
  DraftLine? existing,
  int? initialWeightGrams,
  bool includeVat = true,
  required Future<void> Function() interact,
}) async {
  LineEntryResult? result;
  await tester.binding.setSurfaceSize(const Size(800, 1400));
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () async {
              result = await showLineEntrySheet(
                context,
                barcode: barcode,
                product: product,
                lastPurchase: last,
                existingLine: existing,
                initialWeightGrams: initialWeightGrams,
                includeVat: includeVat,
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  await interact();
  await tester.pumpAndSettle();
  return result;
}

void main() {
  const product = Product(barcode: '0012345', name: 'Süt 1L', currentStock: 5);
  final last = LastPurchase(DateTime(2026, 1, 1), 12, 2500);

  testWidgets('kayıtlı ürün: hızlı buton + son alış fiyatı', (tester) async {
    final r = await _open(tester, product: product, last: last, interact: () async {
      expect(find.text('Süt 1L'), findsOneWidget);
      await tester.tap(find.text('+12'));
      await tester.pump();
      await tester.tap(find.text('+6'));
      await tester.pump();
      expect(find.text('Satır toplamı: 450,00 ₺'), findsOneWidget);
      await tester.tap(find.text('Taslağa ekle'));
    });
    expect(r!.quantity, 18);
    expect(r.unitPriceKurus, 2500);
    expect(r.newProduct, isNull);
  });

  testWidgets('satır toplamı modu birim fiyatı hesaplar', (tester) async {
    final r = await _open(tester, product: product, interact: () async {
      await tester.tap(find.text('+24'));
      await tester.tap(find.text('Satır toplamı'));
      await tester.tap(find.text('KDV dahil'));
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextFormField, 'Satır toplamı (₺)'), '600');
      await tester.pump();
      expect(find.text('Birim fiyat: 25,00 ₺'), findsOneWidget);
      await tester.tap(find.text('Taslağa ekle'));
    });
    expect(r!.quantity, 24);
    expect(r.unitPriceKurus, 2500);
  });

  testWidgets('kayıtsız ürün oluşturulur (varsayılan KDV hariç %1)', (tester) async {
    final r = await _open(tester, interact: () async {
      expect(find.text('Kayıtlı olmayan ürün'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, 'Ürün adı *'), 'Yeni Ürün');
      await tester.enterText(find.widgetWithText(TextFormField, 'Adet'), '3');
      await tester.enterText(find.widgetWithText(TextFormField, 'Birim alış fiyatı (₺)'), '10,00');
      await tester.tap(find.text('Ürünü oluştur ve ekle'));
    });
    expect(r!.newProduct!.name, 'Yeni Ürün');
    expect(r.newProduct!.barcode, '0012345');
    expect(r.newProduct!.purchasePriceKurus, 1000);
    expect(r.unitPriceKurus, 1010); // 10,00 + %1 KDV
  });

  testWidgets('taslakta varsa üstüne ekle / güncelle seçeneği', (tester) async {
    final existing = DraftLine(barcode: '0012345', productName: 'Süt 1L', quantity: 6, unitPriceKurus: 2500);
    final r = await _open(tester, product: product, existing: existing, interact: () async {
      expect(find.text('Üstüne ekle'), findsOneWidget);
      await tester.tap(find.text('+6'));
      await tester.pump();
      expect(find.text('Yeni toplam: 12 ad.'), findsOneWidget);
      await tester.tap(find.text('Adedi güncelle'));
      await tester.pump();
      await tester.tap(find.text('Taslağa ekle'));
    });
    expect(r!.mergeMode, MergeMode.replace);
    expect(r.quantity, 6);
  });

  testWidgets('adet boşsa kabul edilmez', (tester) async {
    final r = await _open(tester, product: product, last: last, interact: () async {
      await tester.tap(find.text('Taslağa ekle'));
      await tester.pump();
      expect(find.text('Geçerli bir adet girin'), findsOneWidget);
      await tester.tap(find.text('Vazgeç'));
    });
    expect(r, isNull);
  });

  testWidgets('KDV hariç + %20 (kozmetik) KDV dahil birim fiyatı hesaplar', (tester) async {
    const cosmetic = Product(barcode: '0012345', name: 'Şampuan', vatRate: 20);
    final r = await _open(tester, product: cosmetic, interact: () async {
      await tester.tap(find.text('+6'));
      await tester.tap(find.text('KDV hariç'));
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextFormField, 'Birim alış fiyatı (₺)'), '100');
      await tester.pump();
      expect(find.textContaining('birim 120,00 ₺'), findsOneWidget);
      expect(find.textContaining('toplam 720,00 ₺'), findsOneWidget);
      await tester.tap(find.text('Taslağa ekle'));
    });
    expect(r!.unitPriceKurus, 12000);
    expect(r.vatRate, 20);
  });

  testWidgets('KDV hariç modunda birim/satır toplamı geçişi çift KDV eklemez', (tester) async {
    const cosmetic = Product(barcode: '0012345', name: 'Şampuan', vatRate: 20);
    final r = await _open(tester, product: cosmetic, interact: () async {
      await tester.tap(find.text('+6'));
      await tester.tap(find.text('KDV hariç'));
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextFormField, 'Birim alış fiyatı (₺)'), '100');
      await tester.pump();
      // Birim -> Satır toplamı -> Birim geçişlerinde KDV tekrar binmemeli
      await tester.tap(find.text('Satır toplamı'));
      await tester.pump();
      expect(find.textContaining('birim 120,00 ₺'), findsOneWidget);
      expect(find.textContaining('toplam 720,00 ₺'), findsOneWidget);
      await tester.tap(find.text('Birim fiyat'));
      await tester.pump();
      expect(find.textContaining('birim 120,00 ₺'), findsOneWidget);
      await tester.tap(find.text('Taslağa ekle'));
    });
    expect(r!.unitPriceKurus, 12000);
  });

  testWidgets('yeni üründe koli içi 0 kabul edilmez', (tester) async {
    final r = await _open(tester, interact: () async {
      await tester.enterText(find.widgetWithText(TextFormField, 'Ürün adı *'), 'Yeni Ürün');
      await tester.enterText(find.widgetWithText(TextFormField, 'Koli içi (ops.)'), '0');
      await tester.enterText(find.widgetWithText(TextFormField, 'Adet'), '3');
      await tester.enterText(find.widgetWithText(TextFormField, 'Birim alış fiyatı (₺)'), '10');
      await tester.tap(find.text('Ürünü oluştur ve ekle'));
      await tester.pump();
      expect(find.text('Geçersiz sayı'), findsOneWidget);
      await tester.tap(find.text('Vazgeç'));
    });
    expect(r, isNull);
  });

  testWidgets('terazi barkodunda ağırlık (kg) otomatik dolar ve satır toplamı gramajdan hesaplanır',
      (tester) async {
    const salca = Product(
      barcode: '2701402',
      name: 'Biber Salçası',
      currentStock: 2000,
      isWeighted: true,
    );
    final lastWeighted = LastPurchase(DateTime(2026, 12, 1), 5000, 15000);
    final r = await _open(
      tester,
      barcode: '2701402',
      product: salca,
      last: lastWeighted,
      initialWeightGrams: 1012,
      interact: () async {
        expect(find.text('1,012'), findsOneWidget);
        expect(find.text('Stok: 2,000 kg'), findsOneWidget);
        expect(find.text('Satır toplamı: 151,80 ₺'), findsOneWidget);
        await tester.tap(find.text('Taslağa ekle'));
      },
    );
    expect(r!.quantity, 1012);
    expect(r.unitPriceKurus, 15000);
    expect(r.isWeighted, true);
  });

  testWidgets('kayıtsız terazi ürünü okutulunca kiloluk otomatik seçili gelir', (tester) async {
    final r = await _open(
      tester,
      barcode: '2701402',
      initialWeightGrams: 1500,
      interact: () async {
        expect(find.text('1,500'), findsOneWidget);
        await tester.enterText(find.widgetWithText(TextFormField, 'Ürün adı *'), 'Domates Salçası');
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Kg alış fiyatı (₺/kg)'),
          '100',
        );
        await tester.pump();
        // Varsayılan KDV hariç + %1 -> 1,500 kg × 101,00 ₺ = 151,50 ₺
        expect(find.textContaining('toplam 151,50 ₺'), findsOneWidget);
        await tester.tap(find.text('Ürünü oluştur ve ekle'));
      },
    );
    expect(r!.isWeighted, true);
    expect(r.quantity, 1500);
    expect(r.newProduct!.isWeighted, true);
    expect(r.newProduct!.barcode, '2701402');
  });

  testWidgets(
      'fiş (KDV\'siz) modunda yeni üründe KDV dahil fiyat girilip ürün KDV\'si ve net fiyatı hesaplanır',
      (tester) async {
    final r = await _open(
      tester,
      barcode: '8690000999999',
      includeVat: false,
      interact: () async {
        await tester.enterText(find.widgetWithText(TextFormField, 'Ürün adı *'), 'Bitkisel Krem');
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Satış fiyatı (KDV dahil)'),
          '120,00',
        );
        await tester.tap(find.text('%20 (Kozmetik)'));
        await tester.pump();
        await tester.enterText(find.widgetWithText(TextFormField, 'Adet'), '2');
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Birim alış fiyatı (₺)'),
          '60,00',
        );
        await tester.pump();
        expect(find.textContaining('Satış KDV hariç: 100,00 ₺'), findsOneWidget);
        expect(find.textContaining('Ürün alış KDV hariç: 50,00 ₺'), findsOneWidget);
        await tester.tap(find.text('Ürünü oluştur ve ekle'));
      },
    );
    expect(r, isNotNull);
    expect(r!.vatRate, 0); // Fiş satırının kendisi KDV'siz
    expect(r.unitPriceKurus, 6000);
    expect(r.newProduct, isNotNull);
    expect(r.newProduct!.vatRate, 20); // Ürün kartı %20 KDV ile kaydedilir
    expect(r.newProduct!.sellingPriceKurus, 10000); // 120 TL KDV dahil -> 100 TL KDV hariç
    expect(r.newProduct!.purchasePriceKurus, 5000); // 60 TL KDV dahil -> 50 TL KDV hariç
  });

  testWidgets(
      'fiş (KDV\'siz) modunda önceki alış kaydı yoksa ürünün KDV dahil alış fiyatı doldurulur',
      (tester) async {
    const cosmetic = Product(
      barcode: '0012345',
      name: 'Şampuan',
      purchasePriceKurus: 10000, // 100 TL KDV hariç -> %20 ile 120 TL KDV dahil
      vatRate: 20,
    );
    final r = await _open(
      tester,
      product: cosmetic,
      includeVat: false,
      interact: () async {
        expect(find.text('120,00'), findsOneWidget);
        await tester.tap(find.text('+6'));
        await tester.pump();
        expect(find.text('Satır toplamı: 720,00 ₺'), findsOneWidget);
        await tester.tap(find.text('Taslağa ekle'));
      },
    );
    expect(r!.unitPriceKurus, 12000);
    expect(r.vatRate, 0);
  });
}
