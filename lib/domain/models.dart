import '../core/money.dart';
import '../core/scale_barcode.dart';

class Product {
  static const List<int> supportedVatRates = [0, 1, 10, 20];

  final String barcode; // TEXT: baştaki sıfırlar korunur
  final String name;
  final int sellingPriceKurus; // KDV HARİÇ satış fiyatı (adet: ₺/adet, tartılı: ₺/kg)
  final int purchasePriceKurus; // KDV HARİÇ alış fiyatı (adet: ₺/adet, tartılı: ₺/kg)
  final int currentStock; // adet ürün: adet, tartılı ürün: gram
  final int? packSize;
  final int vatRate; // KDV yüzdesi: 0, 1 (varsayılan), 10, 20
  final bool isWeighted;
  final bool isActive;

  const Product({
    required this.barcode,
    required this.name,
    this.sellingPriceKurus = 0,
    this.purchasePriceKurus = 0,
    this.currentStock = 0,
    this.packSize,
    this.vatRate = 1,
    this.isWeighted = false,
    this.isActive = true,
  });

  int get sellingPriceWithVatKurus => Money.addVat(sellingPriceKurus, vatRate);
  int get purchasePriceWithVatKurus => Money.addVat(purchasePriceKurus, vatRate);

  factory Product.fromMap(Map<String, Object?> m) => Product(
        barcode: m['barcode'] as String,
        name: m['name'] as String,
        sellingPriceKurus: m['selling_price_kurus'] as int,
        purchasePriceKurus: (m['purchase_price_kurus'] as int?) ?? 0,
        currentStock: m['current_stock'] as int,
        packSize: m['pack_size'] as int?,
        vatRate: (m['vat_rate'] as int?) ?? 1,
        isWeighted: ((m['is_weighted'] as int?) ?? 0) == 1,
        isActive: (m['is_active'] as int) == 1,
      );

  Map<String, Object?> toMap() => {
        'barcode': barcode,
        'name': name,
        'selling_price_kurus': sellingPriceKurus,
        'purchase_price_kurus': purchasePriceKurus,
        'current_stock': currentStock,
        'pack_size': packSize,
        'vat_rate': vatRate,
        'is_weighted': isWeighted ? 1 : 0,
        'is_active': isActive ? 1 : 0,
      };
}

enum ReceiptType {
  receipt('receipt', 'Fiş'),
  invoice('invoice', 'Fatura');

  const ReceiptType(this.dbValue, this.label);
  final String dbValue;
  final String label;

  static ReceiptType fromDb(String? v) =>
      v == 'invoice' ? ReceiptType.invoice : ReceiptType.receipt;
}

class Receipt {
  final String id; // UUID
  final String supplierName;
  final String? receiptNo;
  final DateTime receiptDate;
  final int totalAmountKurus;
  final ReceiptType docType;
  final String? photoLocalPath;
  final String? photoUrl;

  const Receipt({
    required this.id,
    required this.supplierName,
    this.receiptNo,
    required this.receiptDate,
    required this.totalAmountKurus,
    this.docType = ReceiptType.receipt,
    this.photoLocalPath,
    this.photoUrl,
  });

  bool get isInvoice => docType == ReceiptType.invoice;
  bool get hasPhoto =>
      (photoLocalPath != null && photoLocalPath!.isNotEmpty) ||
      (photoUrl != null && photoUrl!.isNotEmpty);

  factory Receipt.fromMap(Map<String, Object?> m) => Receipt(
        id: m['id'] as String,
        supplierName: m['supplier_name'] as String,
        receiptNo: m['receipt_no'] as String?,
        receiptDate: DateTime.parse(m['receipt_date'] as String).toLocal(),
        totalAmountKurus: m['total_amount_kurus'] as int,
        docType: ReceiptType.fromDb(m['doc_type'] as String?),
        photoLocalPath: m['photo_local_path'] as String?,
        photoUrl: m['photo_url'] as String?,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'supplier_name': supplierName,
        'receipt_no': receiptNo,
        'receipt_date': receiptDate.toIso8601String(),
        'total_amount_kurus': totalAmountKurus,
        'doc_type': docType.dbValue,
        'photo_local_path': photoLocalPath,
        'photo_url': photoUrl,
      };
}

class StockEntry {
  final String id; // UUID
  final String receiptId;
  final String barcode;
  final int quantity;
  final int unitPurchasePriceKurus; // KDV DAHİL birim/kg alış fiyatı (kuruş)
  final int vatRate;
  final DateTime? expiryDate; // opsiyonel SKT (YYYY-MM-DD)

  const StockEntry({
    required this.id,
    required this.receiptId,
    required this.barcode,
    required this.quantity,
    required this.unitPurchasePriceKurus,
    this.vatRate = 1,
    this.expiryDate,
  });

  int get lineTotalKurus => quantity * unitPurchasePriceKurus;

  int lineTotalFor({required bool isWeighted}) => isWeighted
      ? ScaleBarcode.lineTotalKurus(quantity, unitPurchasePriceKurus)
      : quantity * unitPurchasePriceKurus;

  int vatFor({required bool isWeighted}) =>
      Money.vatFromGross(lineTotalFor(isWeighted: isWeighted), vatRate);

  static String? formatDateOnly(DateTime? d) {
    if (d == null) return null;
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  factory StockEntry.fromMap(Map<String, Object?> m) => StockEntry(
        id: m['id'] as String,
        receiptId: m['receipt_id'] as String,
        barcode: m['barcode'] as String,
        quantity: m['quantity'] as int,
        unitPurchasePriceKurus: m['unit_purchase_price_kurus'] as int,
        vatRate: (m['vat_rate'] as int?) ?? 1,
        expiryDate: m['expiry_date'] == null
            ? null
            : DateTime.tryParse(m['expiry_date'] as String),
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'receipt_id': receiptId,
        'barcode': barcode,
        'quantity': quantity,
        'unit_purchase_price_kurus': unitPurchasePriceKurus,
        'vat_rate': vatRate,
        'expiry_date': formatDateOnly(expiryDate),
      };
}

class ExpiringBatchRecord {
  final String entryId;
  final String barcode;
  final String productName;
  final bool isWeighted;
  final int currentStock;
  final int batchQuantity;
  final DateTime expiryDate;
  final String supplierName;
  final DateTime receiptDate;

  const ExpiringBatchRecord({
    required this.entryId,
    required this.barcode,
    required this.productName,
    required this.isWeighted,
    required this.currentStock,
    required this.batchQuantity,
    required this.expiryDate,
    required this.supplierName,
    required this.receiptDate,
  });
}

/// Ürünün en son alış bilgisi (stock_entries + receipts birleşimi).
class LastPurchase {
  final DateTime date;
  final int quantity;
  final int unitPriceKurus;
  const LastPurchase(this.date, this.quantity, this.unitPriceKurus);
}

/// Ürün fiyat geçmişi grafiği ve listesi için tek bir tarihsel alış kaydı.
class PurchaseHistoryPoint {
  final String receiptId;
  final DateTime date;
  final String supplierName;
  final String? receiptNo;
  final ReceiptType docType;
  final int quantity;
  final int unitPriceKurus; // o günkü sabit KDV dahil birim/kg alış fiyatı
  final int vatRate;
  final bool isWeighted;

  const PurchaseHistoryPoint({
    required this.receiptId,
    required this.date,
    required this.supplierName,
    this.receiptNo,
    required this.docType,
    required this.quantity,
    required this.unitPriceKurus,
    required this.vatRate,
    required this.isWeighted,
  });
}

/// Arama sonucu: ürün + son alış bilgisi.
class ProductSearchResult {
  final Product product;
  final LastPurchase? lastPurchase;
  const ProductSearchResult(this.product, this.lastPurchase);
}

/// Fiş / fatura geçmişi listesi için özet bilgi.
class ReceiptSummary {
  final Receipt receipt;
  final int lineCount;
  final int totalQuantity; // adetli satırların toplam adedi
  final int totalWeightGrams; // kiloluk satırların toplam gramajı
  final int computedTotalKurus;
  final int totalVatKurus;

  const ReceiptSummary({
    required this.receipt,
    required this.lineCount,
    required this.totalQuantity,
    this.totalWeightGrams = 0,
    required this.computedTotalKurus,
    this.totalVatKurus = 0,
  });

  int get differenceKurus => receipt.totalAmountKurus - computedTotalKurus;

  String get formattedQuantitySummary {
    final parts = <String>[
      if (totalQuantity > 0) '$totalQuantity adet',
      if (totalWeightGrams > 0)
        ScaleBarcode.formatQuantity(totalWeightGrams, isWeighted: true),
    ];
    return parts.isEmpty ? '0 adet' : parts.join(' + ');
  }
}

/// Faturalarda ödenen toplam KDV özeti (yalnızca `docType == invoice` belgeler).
class InvoiceVatSummary {
  final int invoiceCount;
  final int totalGrossKurus;
  final int totalVatKurus;
  final Map<int, int> vatByRate;

  const InvoiceVatSummary({
    required this.invoiceCount,
    required this.totalGrossKurus,
    required this.totalVatKurus,
    required this.vatByRate,
  });

  int get totalNetKurus => totalGrossKurus - totalVatKurus;
}

/// Fiş detayındaki tek bir alış satırı + ürün adı.
class ReceiptEntryDetail {
  final StockEntry entry;
  final String productName;
  final bool isWeighted;

  const ReceiptEntryDetail({
    required this.entry,
    required this.productName,
    this.isWeighted = false,
  });
}

enum PaymentMethod {
  cash('cash', 'Nakit'),
  card('card', 'Kredi Kartı'),
  split('split', 'Nakit + Kart');

  const PaymentMethod(this.dbValue, this.label);
  final String dbValue;
  final String label;

  static PaymentMethod fromDb(String v) => switch (v) {
        'card' => PaymentMethod.card,
        'split' => PaymentMethod.split,
        _ => PaymentMethod.cash,
      };
}

class Sale {
  final String id; // UUID
  final DateTime saleDate;
  final PaymentMethod paymentMethod;
  final int subtotalKurus;
  final int finalTotalKurus;
  final int priceAdjustmentKurus; // finalTotalKurus - subtotalKurus
  final int cashAmountKurus;
  final int cardAmountKurus;
  final bool isCancelled;
  final DateTime? cancelledAt;

  const Sale({
    required this.id,
    required this.saleDate,
    required this.paymentMethod,
    required this.subtotalKurus,
    required this.finalTotalKurus,
    required this.priceAdjustmentKurus,
    int? cashAmountKurus,
    int? cardAmountKurus,
    this.isCancelled = false,
    this.cancelledAt,
  })  : cashAmountKurus = cashAmountKurus ??
            (paymentMethod == PaymentMethod.cash ? finalTotalKurus : 0),
        cardAmountKurus = cardAmountKurus ??
            (paymentMethod == PaymentMethod.card ? finalTotalKurus : 0);

  bool get isSplitPayment =>
      paymentMethod == PaymentMethod.split || (cashAmountKurus > 0 && cardAmountKurus > 0);

  String get paymentSummary => isSplitPayment
      ? 'Nakit ${Money.format(cashAmountKurus, withSymbol: true)} + Kart ${Money.format(cardAmountKurus, withSymbol: true)}'
      : paymentMethod.label;

  factory Sale.fromMap(Map<String, Object?> m) {
    final method = PaymentMethod.fromDb(m['payment_method'] as String);
    final finalTotal = m['final_total_kurus'] as int;
    final rawCash = (m['cash_amount_kurus'] as num?)?.toInt();
    final rawCard = (m['card_amount_kurus'] as num?)?.toInt();
    final hasExplicitAmounts = (rawCash != null && rawCash > 0) || (rawCard != null && rawCard > 0);
    final cashAmt = hasExplicitAmounts
        ? (rawCash ?? 0)
        : (method == PaymentMethod.cash ? finalTotal : 0);
    final cardAmt = hasExplicitAmounts
        ? (rawCard ?? 0)
        : (method == PaymentMethod.card ? finalTotal : 0);
    return Sale(
      id: m['id'] as String,
      saleDate: DateTime.parse(m['sale_date'] as String).toLocal(),
      paymentMethod: method,
      subtotalKurus: m['subtotal_kurus'] as int,
      finalTotalKurus: finalTotal,
      priceAdjustmentKurus: m['price_adjustment_kurus'] as int,
      cashAmountKurus: cashAmt,
      cardAmountKurus: cardAmt,
      isCancelled: ((m['is_cancelled'] as int?) ?? 0) == 1,
      cancelledAt: m['cancelled_at'] == null
          ? null
          : DateTime.parse(m['cancelled_at'] as String).toLocal(),
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'sale_date': saleDate.toIso8601String(),
        'payment_method': paymentMethod.dbValue,
        'subtotal_kurus': subtotalKurus,
        'final_total_kurus': finalTotalKurus,
        'price_adjustment_kurus': priceAdjustmentKurus,
        'cash_amount_kurus': cashAmountKurus,
        'card_amount_kurus': cardAmountKurus,
        'is_cancelled': isCancelled ? 1 : 0,
        'cancelled_at': cancelledAt?.toIso8601String(),
      };
}

class SaleHistoryItem {
  final Sale sale;
  final int itemCount;

  const SaleHistoryItem({
    required this.sale,
    required this.itemCount,
  });
}

class SaleItemDetail {
  final SaleItem item;
  final String productName;

  const SaleItemDetail({
    required this.item,
    required this.productName,
  });
}

class StockAdjustmentRecord {
  final String id;
  final String barcode;
  final String productName;
  final bool isWeighted;
  final int delta; // + veya - (adet veya gram)
  final String reason; // boş olabilir
  final DateTime createdAt;

  const StockAdjustmentRecord({
    required this.id,
    required this.barcode,
    required this.productName,
    required this.isWeighted,
    required this.delta,
    required this.reason,
    required this.createdAt,
  });
}

class SaleItem {
  final String id; // UUID
  final String saleId;
  final String barcode;
  final int quantity; // adet veya gram
  final bool isWeighted;
  final int unitPriceKurus; // KDV HARİÇ adet fiyatı veya kg fiyatı (kuruş)
  final int lineTotalKurus; // KDV DAHİL satır toplamı (kuruş)
  final int vatRate;
  final int vatKurus;
  final int returnedQuantity; // İade/iptal edilen adet veya gram

  const SaleItem({
    required this.id,
    required this.saleId,
    required this.barcode,
    required this.quantity,
    required this.isWeighted,
    required this.unitPriceKurus,
    required this.lineTotalKurus,
    this.vatRate = 1,
    this.vatKurus = 0,
    this.returnedQuantity = 0,
  });

  int get remainingQuantity => quantity - returnedQuantity;
  bool get isFullyReturned => returnedQuantity >= quantity;
  bool get hasReturn => returnedQuantity > 0;

  factory SaleItem.fromMap(Map<String, Object?> m) => SaleItem(
        id: m['id'] as String,
        saleId: m['sale_id'] as String,
        barcode: m['barcode'] as String,
        quantity: m['quantity'] as int,
        isWeighted: ((m['is_weighted'] as int?) ?? 0) == 1,
        unitPriceKurus: m['unit_price_kurus'] as int,
        lineTotalKurus: m['line_total_kurus'] as int,
        vatRate: (m['vat_rate'] as int?) ?? 1,
        vatKurus: (m['vat_kurus'] as int?) ?? 0,
        returnedQuantity: (m['returned_quantity'] as int?) ?? 0,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'sale_id': saleId,
        'barcode': barcode,
        'quantity': quantity,
        'is_weighted': isWeighted ? 1 : 0,
        'unit_price_kurus': unitPriceKurus,
        'line_total_kurus': lineTotalKurus,
        'vat_rate': vatRate,
        'vat_kurus': vatKurus,
        'returned_quantity': returnedQuantity,
      };
}

class ProductSalesSummary {
  final String barcode;
  final String productName;
  final bool isWeighted;
  final int totalQuantity; // adet veya gram
  final int totalRevenueKurus;
  final int totalCostKurus;

  const ProductSalesSummary({
    required this.barcode,
    required this.productName,
    required this.isWeighted,
    required this.totalQuantity,
    required this.totalRevenueKurus,
    this.totalCostKurus = 0,
  });

  int get profitKurus => totalCostKurus > 0 ? totalRevenueKurus - totalCostKurus : 0;
}

class SalesReportSummary {
  final int saleCount;
  final int subtotalKurus; // KDV dahil liste toplamı
  final int finalTotalKurus; // KDV dahil tahsil edilen toplam
  final int totalAdjustmentKurus;
  final int adjustedSaleCount;
  final int cashTotalKurus;
  final int cardTotalKurus;
  final int totalVatKurus;
  final Map<int, int> vatByRate; // KDV oranı -> kuruş toplamı
  final int totalCostKurus;
  final int costedRevenueKurus;
  final int uncostedItemCount;
  final List<ProductSalesSummary> byProduct;

  const SalesReportSummary({
    required this.saleCount,
    required this.subtotalKurus,
    required this.finalTotalKurus,
    required this.totalAdjustmentKurus,
    required this.adjustedSaleCount,
    required this.cashTotalKurus,
    required this.cardTotalKurus,
    this.totalVatKurus = 0,
    this.vatByRate = const {},
    this.totalCostKurus = 0,
    this.costedRevenueKurus = 0,
    this.uncostedItemCount = 0,
    required this.byProduct,
  });

  int get netSubtotalKurus => subtotalKurus - totalVatKurus;

  /// Alış fiyatı bilinen satırların (kasa düzleme/indirim farkı düşülerek) tahmini net kârı.
  int get estimatedProfitKurus =>
      costedRevenueKurus > 0 ? (costedRevenueKurus + totalAdjustmentKurus) - totalCostKurus : 0;
}

/// Tedarikçi bazlı alım özeti.
class SupplierSummary {
  final String supplierName;
  final int receiptCount;
  final int invoiceCount;
  final int totalAmountKurus;
  final DateTime lastReceiptDate;

  const SupplierSummary({
    required this.supplierName,
    required this.receiptCount,
    required this.invoiceCount,
    required this.totalAmountKurus,
    required this.lastReceiptDate,
  });

  int get totalDocumentCount => receiptCount + invoiceCount;
}

/// İşletme gider/masraf kaydı (kira, maaş, elektrik, yemek, günlük ihtiyaç vb.).
class Expense {
  static const List<String> defaultCategories = [
    'Kira',
    'Maaş',
    'Elektrik',
    'Su / Doğalgaz',
    'Yemek / Çay',
    'Kargo / Nakliye',
    'Günlük İhtiyaç',
    'Vergi / Muhasebe',
    'Diğer',
  ];

  final String id; // UUID
  final DateTime expenseDate;
  final String category;
  final int amountKurus;
  final PaymentMethod paymentMethod;
  final String? note;
  final bool isDeleted;

  const Expense({
    required this.id,
    required this.expenseDate,
    required this.category,
    required this.amountKurus,
    this.paymentMethod = PaymentMethod.cash,
    this.note,
    this.isDeleted = false,
  });

  factory Expense.fromMap(Map<String, Object?> m) => Expense(
        id: m['id'] as String,
        expenseDate: DateTime.parse(m['expense_date'] as String).toLocal(),
        category: m['category'] as String,
        amountKurus: (m['amount_kurus'] as num).toInt(),
        paymentMethod: PaymentMethod.fromDb((m['payment_method'] as String?) ?? 'cash'),
        note: m['note'] as String?,
        isDeleted: ((m['is_deleted'] as int?) ?? 0) == 1,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'expense_date': expenseDate.toIso8601String(),
        'category': category,
        'amount_kurus': amountKurus,
        'payment_method': paymentMethod.dbValue,
        'note': note,
        'is_deleted': isDeleted ? 1 : 0,
      };
}

class ExpenseSummary {
  final int count;
  final int totalKurus;
  final int cashTotalKurus;
  final int cardTotalKurus;
  final Map<String, int> byCategory;

  const ExpenseSummary({
    required this.count,
    required this.totalKurus,
    required this.cashTotalKurus,
    required this.cardTotalKurus,
    required this.byCategory,
  });

  static const empty = ExpenseSummary(
    count: 0,
    totalKurus: 0,
    cashTotalKurus: 0,
    cardTotalKurus: 0,
    byCategory: {},
  );
}
