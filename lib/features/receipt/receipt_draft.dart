import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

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
  });

  final String barcode;
  final String productName;
  int quantity; // adetli: adet, kiloluk: gram
  int unitPriceKurus; // adetli: ₺/adet, kiloluk: ₺/kg (kuruş)
  final bool isWeighted;

  int get lineTotalKurus => isWeighted
      ? ScaleBarcode.lineTotalKurus(quantity, unitPriceKurus)
      : quantity * unitPriceKurus;

  Map<String, Object?> toJson() => {
        'barcode': barcode,
        'productName': productName,
        'quantity': quantity,
        'unitPriceKurus': unitPriceKurus,
        'isWeighted': isWeighted,
      };

  factory DraftLine.fromJson(Map<String, dynamic> j) => DraftLine(
        barcode: j['barcode'] as String,
        productName: j['productName'] as String,
        quantity: j['quantity'] as int,
        unitPriceKurus: j['unitPriceKurus'] as int,
        isWeighted: (j['isWeighted'] as bool?) ?? false,
      );
}

/// Mal kabul fişi taslak oturumu. Onaylanana kadar yalnızca bellekte tutulur.
class ReceiptDraft extends ChangeNotifier {
  ReceiptDraft({
    required this.supplierName,
    required this.receiptDate,
    this.receiptNo,
    String? id,
  }) : id = id ?? const Uuid().v4();

  Map<String, Object?> toJson() => {
        'id': id,
        'supplierName': supplierName,
        'receiptDate': receiptDate.toIso8601String(),
        'receiptNo': receiptNo,
        'lines': _lines.map((l) => l.toJson()).toList(),
      };

  factory ReceiptDraft.fromJson(Map<String, dynamic> j) {
    final d = ReceiptDraft(
      id: j['id'] as String,
      supplierName: j['supplierName'] as String,
      receiptDate: DateTime.parse(j['receiptDate'] as String),
      receiptNo: j['receiptNo'] as String?,
    );
    for (final l in (j['lines'] as List)) {
      d._lines.add(DraftLine.fromJson(Map<String, dynamic>.from(l as Map)));
    }
    return d;
  }

  /// Onay için veritabanı modellerine dönüştürür. [totalAmountKurus] fişin dip toplamıdır.
  (Receipt, List<StockEntry>) toRecords({required int totalAmountKurus}) {
    const uuid = Uuid();
    final receipt = Receipt(
      id: id,
      supplierName: supplierName,
      receiptNo: receiptNo,
      receiptDate: receiptDate,
      totalAmountKurus: totalAmountKurus,
    );
    final entries = [
      for (final l in _lines)
        StockEntry(
          id: uuid.v4(),
          receiptId: id,
          barcode: l.barcode,
          quantity: l.quantity,
          unitPurchasePriceKurus: l.unitPriceKurus,
        ),
    ];
    return (receipt, entries);
  }

  final String id; // receipts.id olarak kullanılacak UUID
  final String supplierName;
  final DateTime receiptDate;
  final String? receiptNo;

  final List<DraftLine> _lines = [];
  List<DraftLine> get lines => List.unmodifiable(_lines);

  bool get isEmpty => _lines.isEmpty;
  int get totalKurus => _lines.fold(0, (sum, l) => sum + l.lineTotalKurus);
  int get totalQuantity => _lines.fold(0, (sum, l) => sum + l.quantity);

  DraftLine? lineFor(String barcode) {
    for (final l in _lines) {
      if (l.barcode == barcode) return l;
    }
    return null;
  }

  /// Yeni satır ekler; barkod zaten varsa satırı değiştirir (adet + fiyat).
  void putLine(DraftLine line) {
    final existing = lineFor(line.barcode);
    if (existing == null) {
      _lines.add(line);
    } else {
      existing
        ..quantity = line.quantity
        ..unitPriceKurus = line.unitPriceKurus;
    }
    notifyListeners();
  }

  /// "Üstüne ekle": mevcut adede ekler, birim fiyatı günceller.
  void addToLine(String barcode, int extraQuantity, int unitPriceKurus) {
    final existing = lineFor(barcode);
    if (existing == null) return;
    existing
      ..quantity += extraQuantity
      ..unitPriceKurus = unitPriceKurus;
    notifyListeners();
  }

  void removeLine(String barcode) {
    _lines.removeWhere((l) => l.barcode == barcode);
    notifyListeners();
  }
}
