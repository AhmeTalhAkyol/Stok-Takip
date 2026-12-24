import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stok_takip/data/app_database.dart';
import 'package:stok_takip/data/product_repository.dart';
import 'package:stok_takip/data/receipt_repository.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/receipt/receipt_draft.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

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

  test('kiloluk ürün mal kabul taslağı, fiş onayı ve fiş geçmişi gramajdan doğru hesaplanır',
      () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    final products = ProductRepository(db);
    final receipts = ReceiptRepository(db);

    await products.insert(const Product(
      barcode: '2701402',
      name: 'Biber Salçası',
      sellingPriceKurus: 20000,
      currentStock: 500, // 0,500 kg
      isWeighted: true,
    ));

    final draft = ReceiptDraft(
      supplierName: 'Toptancı',
      receiptDate: DateTime(2026, 12, 24),
      docType: ReceiptType.invoice,
    );
    draft.putLine(DraftLine(
      barcode: '2701402',
      productName: 'Biber Salçası',
      quantity: 1012, // 1,012 kg
      unitPriceKurus: 15000, // 150,00 TL/kg
      isWeighted: true,
    ));
    expect(draft.totalKurus, 15180); // 151,80 TL

    final (receipt, entries) = draft.toRecords(totalAmountKurus: 15180);
    await receipts.confirmReceipt(receipt, entries);

    expect((await products.getByBarcode('2701402'))!.currentStock, 1512);

    final summaries = await receipts.listReceipts();
    expect(summaries.length, 1);
    expect(summaries.first.receipt.docType, ReceiptType.invoice);
    expect(summaries.first.computedTotalKurus, 15180);
    expect(summaries.first.totalVatKurus, 150);
    expect(summaries.first.differenceKurus, 0);

    final details = await receipts.getEntries(receipt.id);
    expect(details.single.isWeighted, true);
    expect(details.single.entry.lineTotalFor(isWeighted: true), 15180);
    expect(draft.totalVatKurus, 150); // 151,80 TL içindeki %1 KDV = 1,50 TL
    expect(draft.netTotalKurus, 15030);

    // Ayrıca bir Fiş (KDV'siz) ekleyelim -> fatura KDV toplamına dahil olmamalı.
    final fisDraft = ReceiptDraft(
      supplierName: 'Pazar',
      receiptDate: DateTime(2026, 12, 24),
      docType: ReceiptType.receipt,
    );
    fisDraft.putLine(DraftLine(
      barcode: '2701402',
      productName: 'Biber Salçası',
      quantity: 1000,
      unitPriceKurus: 10000,
      isWeighted: true,
      vatRate: 20, // fiş olduğu için yok sayılmalı
    ));
    expect(fisDraft.totalVatKurus, 0);
    final (fis, fisEntries) = fisDraft.toRecords(totalAmountKurus: 10000);
    await receipts.confirmReceipt(fis, fisEntries);

    expect((await receipts.listReceipts(docType: ReceiptType.receipt)).length, 1);
    expect((await receipts.listReceipts(docType: ReceiptType.invoice)).length, 1);

    final invVat = await receipts.getInvoiceVatSummary();
    expect(invVat.invoiceCount, 1);
    expect(invVat.totalVatKurus, 150);
    expect(invVat.vatByRate[1], 150);
  });
}
