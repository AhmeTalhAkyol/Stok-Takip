import 'package:flutter_test/flutter_test.dart';
import 'package:stok_takip/features/receipt/receipt_draft.dart';

void main() {
  test('taslak: ekle, üstüne ekle, güncelle, sil, toplam', () {
    final d = ReceiptDraft(supplierName: 'A', receiptDate: DateTime(2026, 1, 1));
    expect(d.id.length, 36); // UUID
    d.putLine(DraftLine(barcode: '001', productName: 'X', quantity: 6, unitPriceKurus: 250));
    d.putLine(DraftLine(barcode: '002', productName: 'Y', quantity: 2, unitPriceKurus: 1000));
    expect(d.totalKurus, 3500);
    d.addToLine('001', 6, 250);
    expect(d.lineFor('001')!.quantity, 12);
    d.putLine(DraftLine(barcode: '001', productName: 'X', quantity: 24, unitPriceKurus: 200));
    expect(d.lines.length, 2);
    expect(d.totalKurus, 24 * 200 + 2000);
    d.removeLine('002');
    expect(d.totalKurus, 4800);
    expect(d.totalQuantity, 24);
  });
}
