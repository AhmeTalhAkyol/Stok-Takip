class Product {
  final String barcode; // TEXT: baştaki sıfırlar korunur
  final String name;
  final int sellingPriceKurus;
  final int currentStock;
  final int? packSize;
  final bool isActive;

  const Product({
    required this.barcode,
    required this.name,
    this.sellingPriceKurus = 0,
    this.currentStock = 0,
    this.packSize,
    this.isActive = true,
  });

  factory Product.fromMap(Map<String, Object?> m) => Product(
        barcode: m['barcode'] as String,
        name: m['name'] as String,
        sellingPriceKurus: m['selling_price_kurus'] as int,
        currentStock: m['current_stock'] as int,
        packSize: m['pack_size'] as int?,
        isActive: (m['is_active'] as int) == 1,
      );

  Map<String, Object?> toMap() => {
        'barcode': barcode,
        'name': name,
        'selling_price_kurus': sellingPriceKurus,
        'current_stock': currentStock,
        'pack_size': packSize,
        'is_active': isActive ? 1 : 0,
      };
}

class Receipt {
  final String id; // UUID
  final String supplierName;
  final String? receiptNo;
  final DateTime receiptDate;
  final int totalAmountKurus;

  const Receipt({
    required this.id,
    required this.supplierName,
    this.receiptNo,
    required this.receiptDate,
    required this.totalAmountKurus,
  });

  factory Receipt.fromMap(Map<String, Object?> m) => Receipt(
        id: m['id'] as String,
        supplierName: m['supplier_name'] as String,
        receiptNo: m['receipt_no'] as String?,
        receiptDate: DateTime.parse(m['receipt_date'] as String),
        totalAmountKurus: m['total_amount_kurus'] as int,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'supplier_name': supplierName,
        'receipt_no': receiptNo,
        'receipt_date': receiptDate.toIso8601String(),
        'total_amount_kurus': totalAmountKurus,
      };
}

class StockEntry {
  final String id; // UUID
  final String receiptId;
  final String barcode;
  final int quantity;
  final int unitPurchasePriceKurus;

  const StockEntry({
    required this.id,
    required this.receiptId,
    required this.barcode,
    required this.quantity,
    required this.unitPurchasePriceKurus,
  });

  int get lineTotalKurus => quantity * unitPurchasePriceKurus;

  factory StockEntry.fromMap(Map<String, Object?> m) => StockEntry(
        id: m['id'] as String,
        receiptId: m['receipt_id'] as String,
        barcode: m['barcode'] as String,
        quantity: m['quantity'] as int,
        unitPurchasePriceKurus: m['unit_purchase_price_kurus'] as int,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'receipt_id': receiptId,
        'barcode': barcode,
        'quantity': quantity,
        'unit_purchase_price_kurus': unitPurchasePriceKurus,
      };
}

/// Ürünün en son alış bilgisi (stock_entries + receipts birleşimi).
class LastPurchase {
  final DateTime date;
  final int quantity;
  final int unitPriceKurus;
  const LastPurchase(this.date, this.quantity, this.unitPriceKurus);
}

/// Arama sonucu: ürün + son alış bilgisi.
class ProductSearchResult {
  final Product product;
  final LastPurchase? lastPurchase;
  const ProductSearchResult(this.product, this.lastPurchase);
}

/// Fiş geçmişi listesi için özet bilgi.
class ReceiptSummary {
  final Receipt receipt;
  final int lineCount;
  final int totalQuantity;
  final int computedTotalKurus;

  const ReceiptSummary({
    required this.receipt,
    required this.lineCount,
    required this.totalQuantity,
    required this.computedTotalKurus,
  });

  int get differenceKurus => receipt.totalAmountKurus - computedTotalKurus;
}

/// Fiş detayındaki tek bir alış satırı + ürün adı.
class ReceiptEntryDetail {
  final StockEntry entry;
  final String productName;

  const ReceiptEntryDetail({
    required this.entry,
    required this.productName,
  });
}
