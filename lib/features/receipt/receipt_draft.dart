import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../domain/models.dart';

/// Taslak fişteki bir satır (henüz veritabanına yazılmadı).
class DraftLine {
  DraftLine({
    required this.barcode,
    required this.productName,
    required this.quantity,
    required this.unitPriceKurus,
    this.isWeighted = false,
    this.vatRate = 1,
    this.expiryDate,
  });

  final String barcode;
  final String productName;
  int quantity; // adetli: adet, kiloluk: gram
  int unitPriceKurus; // KDV DAHİL: adetli ₺/adet, kiloluk ₺/kg (kuruş)
  final bool isWeighted;
  int vatRate;
  DateTime? expiryDate;

  int get lineTotalKurus => isWeighted
      ? ScaleBarcode.lineTotalKurus(quantity, unitPriceKurus)
      : quantity * unitPriceKurus;

  int get vatKurus => Money.vatFromGross(lineTotalKurus, vatRate);
  int get netLineTotalKurus => lineTotalKurus - vatKurus;

  Map<String, Object?> toJson() => {
        'barcode': barcode,
        'productName': productName,
        'quantity': quantity,
        'unitPriceKurus': unitPriceKurus,
        'isWeighted': isWeighted,
        'vatRate': vatRate,
        'expiryDate': StockEntry.formatDateOnly(expiryDate),
      };

  factory DraftLine.fromJson(Map<String, dynamic> j) => DraftLine(
        barcode: j['barcode'] as String,
        productName: j['productName'] as String,
        quantity: j['quantity'] as int,
        unitPriceKurus: j['unitPriceKurus'] as int,
        isWeighted: (j['isWeighted'] as bool?) ?? false,
        vatRate: (j['vatRate'] as int?) ?? 1,
        expiryDate: j['expiryDate'] == null
            ? null
            : DateTime.tryParse(j['expiryDate'] as String),
      );
}

/// Mal kabul fişi / faturası taslak oturumu. Onaylanana kadar yalnızca bellekte tutulur.
class ReceiptDraft extends ChangeNotifier {
  ReceiptDraft({
    required this.supplierName,
    required this.receiptDate,
    this.receiptNo,
    this.docType = ReceiptType.receipt,
    this.photoLocalPath,
    String? id,
  }) : id = id ?? const Uuid().v4();

  bool get isInvoice => docType == ReceiptType.invoice;

  Map<String, Object?> toJson() => {
        'id': id,
        'supplierName': supplierName,
        'receiptDate': receiptDate.toIso8601String(),
        'receiptNo': receiptNo,
        'docType': docType.dbValue,
        'photoLocalPath': photoLocalPath,
        'lines': _lines.map((l) => l.toJson()).toList(),
      };

  factory ReceiptDraft.fromJson(Map<String, dynamic> j) {
    final d = ReceiptDraft(
      id: j['id'] as String,
      supplierName: j['supplierName'] as String,
      receiptDate: DateTime.parse(j['receiptDate'] as String),
      receiptNo: j['receiptNo'] as String?,
      docType: ReceiptType.fromDb(j['docType'] as String?),
      photoLocalPath: j['photoLocalPath'] as String?,
    );
    for (final l in (j['lines'] as List)) {
      d._lines.add(DraftLine.fromJson(Map<String, dynamic>.from(l as Map)));
    }
    return d;
  }

  /// Onay için veritabanı modellerine dönüştürür. [totalAmountKurus] belgenin dip toplamıdır.
  (Receipt, List<StockEntry>) toRecords({required int totalAmountKurus}) {
    const uuid = Uuid();
    final receipt = Receipt(
      id: id,
      supplierName: supplierName,
      receiptNo: receiptNo,
      receiptDate: receiptDate,
      totalAmountKurus: totalAmountKurus,
      docType: docType,
      photoLocalPath: photoLocalPath,
    );
    final entries = [
      for (final l in _lines)
        StockEntry(
          id: uuid.v4(),
          receiptId: id,
          barcode: l.barcode,
          quantity: l.quantity,
          unitPurchasePriceKurus: l.unitPriceKurus,
          vatRate: isInvoice ? l.vatRate : 0,
          expiryDate: l.expiryDate,
        ),
    ];
    return (receipt, entries);
  }

  final String id; // receipts.id olarak kullanılacak UUID
  final String supplierName;
  final DateTime receiptDate;
  final String? receiptNo;
  final ReceiptType docType;
  String? photoLocalPath;

  void setPhotoLocalPath(String? path) {
    photoLocalPath = path;
    notifyListeners();
  }

  final List<DraftLine> _lines = [];
  List<DraftLine> get lines => List.unmodifiable(_lines);

  bool get isEmpty => _lines.isEmpty;
  int get totalKurus => _lines.fold(0, (sum, l) => sum + l.lineTotalKurus);
  int get totalVatKurus => isInvoice ? _lines.fold(0, (sum, l) => sum + l.vatKurus) : 0;
  int get netTotalKurus => totalKurus - totalVatKurus;
  int get totalQuantity =>
      _lines.where((l) => !l.isWeighted).fold(0, (sum, l) => sum + l.quantity);
  int get totalWeightGrams =>
      _lines.where((l) => l.isWeighted).fold(0, (sum, l) => sum + l.quantity);

  String get formattedQuantitySummary {
    final parts = <String>[
      if (totalQuantity > 0) '$totalQuantity adet',
      if (totalWeightGrams > 0)
        ScaleBarcode.formatQuantity(totalWeightGrams, isWeighted: true),
    ];
    return parts.isEmpty ? '0 adet' : parts.join(' + ');
  }

  Map<int, int> get vatBreakdown {
    if (!isInvoice) return const {};
    final map = <int, int>{};
    for (final l in _lines) {
      if (l.vatKurus > 0) {
        map[l.vatRate] = (map[l.vatRate] ?? 0) + l.vatKurus;
      }
    }
    return map;
  }

  DraftLine? lineFor(String barcode) {
    for (final l in _lines) {
      if (l.barcode == barcode) return l;
    }
    return null;
  }

  /// Yeni satır ekler; barkod zaten varsa satırı değiştirir (adet + fiyat + SKT).
  void putLine(DraftLine line) {
    final existing = lineFor(line.barcode);
    if (existing == null) {
      _lines.add(line);
    } else {
      existing
        ..quantity = line.quantity
        ..unitPriceKurus = line.unitPriceKurus
        ..vatRate = line.vatRate
        ..expiryDate = line.expiryDate;
    }
    notifyListeners();
  }

  /// "Üstüne ekle": mevcut adede ekler, birim fiyatı, KDV oranını ve (varsa) SKT'yi günceller.
  void addToLine(
    String barcode,
    int extraQuantity,
    int unitPriceKurus, {
    int? vatRate,
    DateTime? expiryDate,
  }) {
    final existing = lineFor(barcode);
    if (existing == null) return;
    existing
      ..quantity += extraQuantity
      ..unitPriceKurus = unitPriceKurus;
    if (vatRate != null) existing.vatRate = vatRate;
    if (expiryDate != null) existing.expiryDate = expiryDate;
    notifyListeners();
  }

  void removeLine(String barcode) {
    _lines.removeWhere((l) => l.barcode == barcode);
    notifyListeners();
  }
}
