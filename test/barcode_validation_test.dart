import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:stok_takip/core/barcode_scanner_view.dart';

void main() {
  test('gerçek defter EAN-13 kabul edilir; 12 haneli UPC-A yanlış okuması reddedilir', () {
    expect(BarcodeValidator.isValidForFormat('8697236135556', BarcodeFormat.ean13), true);
    expect(BarcodeValidator.isValidForFormat('2701402010120', BarcodeFormat.ean13), true);
    expect(BarcodeValidator.isValidForFormat('2701402010129', BarcodeFormat.ean13), false);
    // Yıpranmış barkodda baştaki 8'i düşüren UPC-A artık kapalı
    expect(BarcodeValidator.isValidForFormat('697746135556', BarcodeFormat.upcA), false);
    expect(BarcodeValidator.retailFormats.contains(BarcodeFormat.upcA), false);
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
    // Barkod kadrajdan çıkarılıp 2 sn beklendikten sonra tekrar okutulabilir
    expect(s.feed('8697236135556', now: t0.add(const Duration(milliseconds: 7000))), isNull);
    expect(
      s.feed('8697236135556', now: t0.add(const Duration(milliseconds: 7120))),
      '8697236135556',
    );
  });
}
