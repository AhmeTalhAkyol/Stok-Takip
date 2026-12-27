import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:stok_takip/core/barcode_scanner_view.dart';

void main() {
  test('EAN-13 ve 12 haneli UPC-A (ithal ürün) kabul edilir; hatalı kontrol hanesi reddedilir', () {
    expect(BarcodeValidator.isValidForFormat('8697236135556', BarcodeFormat.ean13), true);
    expect(BarcodeValidator.isValidForFormat('2701402010120', BarcodeFormat.ean13), true);
    expect(BarcodeValidator.isValidForFormat('2701402010129', BarcodeFormat.ean13), false);
    // İthal/ABD takviye ürünlerinde kullanılan 12 haneli UPC-A (ör. 795292060183)
    expect(BarcodeValidator.isValidForFormat('795292060183', BarcodeFormat.upcA), true);
    expect(BarcodeValidator.isValidForFormat('795292060189', BarcodeFormat.upcA), false);
    expect(BarcodeValidator.retailFormats.contains(BarcodeFormat.upcA), true);
    expect(BarcodeValidator.retailFormats.contains(BarcodeFormat.itf2of5), false);
    expect(BarcodeValidator.retailFormats.contains(BarcodeFormat.code39), false);
  });

  test('BarcodeStabilizer tek karelik hatalı okumayı eler, 2 kare üst üste gelince onaylar', () {
    final s = BarcodeStabilizer();
    final t0 = DateTime(2026, 12, 24, 0, 0, 0);

    // Tek bir gürültülü kare -> kabul edilmez
    expect(s.feed('8697746135556', now: t0), isNull);
    // Doğru barkod 1. kare -> henüz bekleniyor
    expect(s.feed('8697236135556', now: t0.add(const Duration(milliseconds: 120))), isNull);
    // Doğru barkod 2. kare -> ONAYLANDI
    expect(
      s.feed('8697236135556', now: t0.add(const Duration(milliseconds: 240))),
      '8697236135556',
    );
    // Cooldown içinde aynı barkod tekrar tetiklenmez; kadrajda kaldıkça 5 sn bile olsa 2. ürün olmaz
    for (var ms = 500; ms <= 5000; ms += 500) {
      expect(s.feed('8697236135556', now: t0.add(Duration(milliseconds: ms))), isNull);
    }
    // 2 sn odak kaybında bile aynı barkod hâlâ engellenir (3.5 sn koruma)
    expect(s.feed('8697236135556', now: t0.add(const Duration(milliseconds: 7000))), isNull);
    // Barkod kadrajdan çıkarılıp 3.5 sn'den fazla beklendikten sonra tekrar okutulabilir
    expect(s.feed('8697236135556', now: t0.add(const Duration(milliseconds: 11000))), isNull);
    expect(
      s.feed('8697236135556', now: t0.add(const Duration(milliseconds: 11120))),
      '8697236135556',
    );
  });
}
