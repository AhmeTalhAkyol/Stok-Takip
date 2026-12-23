import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:stok_takip/core/barcode_scanner_view.dart';

void main() {
  test('geçerli EAN-13, EAN-8, UPC-A kabul edilir; bozuk kontrol hanesi reddedilir', () {
    expect(BarcodeValidator.isValidForFormat('2701402010120', BarcodeFormat.ean13), true);
    expect(BarcodeValidator.isValidForFormat('2701402010129', BarcodeFormat.ean13), false);
    expect(BarcodeValidator.isValidForFormat('96385074', BarcodeFormat.ean8), true);
    expect(BarcodeValidator.isValidForFormat('96385075', BarcodeFormat.ean8), false);
    expect(BarcodeValidator.isValidForFormat('036000291452', BarcodeFormat.upcA), true);
    expect(BarcodeValidator.isValidForFormat('036000291459', BarcodeFormat.upcA), false);
  });

  test('itf2of5 ve code39 yanlış kısmi okumaları önlemek için kapalıdır', () {
    expect(BarcodeValidator.retailFormats.contains(BarcodeFormat.itf2of5), false);
    expect(BarcodeValidator.retailFormats.contains(BarcodeFormat.code39), false);
    expect(BarcodeValidator.isValidForFormat('123456', BarcodeFormat.itf2of5), false);
    expect(BarcodeValidator.isValidForFormat('123456', BarcodeFormat.code39), false);
  });
}
