import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../core/scale_barcode.dart';
import '../../core/trusted_clock.dart';
import '../../domain/models.dart';

class SaleCartLine {
  SaleCartLine({
    required this.lineId,
    required this.barcode,
    required this.productName,
    required this.isWeighted,
    required this.quantity,
    required this.unitPriceKurus,
  });

  final String lineId;
  final String barcode;
  final String productName;
  final bool isWeighted;

  /// Adetli üründe adet, kiloluk üründe gram.
  int quantity;

  /// Adetli üründe adet fiyatı, kiloluk üründe kg fiyatı (kuruş).
  final int unitPriceKurus;

  int get lineTotalKurus => isWeighted
      ? ScaleBarcode.lineTotalKurus(quantity, unitPriceKurus)
      : quantity * unitPriceKurus;
}

class SaleCart extends ChangeNotifier {
  static const _uuid = Uuid();
  final List<SaleCartLine> _lines = [];

  List<SaleCartLine> get lines => List.unmodifiable(_lines);
  bool get isEmpty => _lines.isEmpty;
  int get lineCount => _lines.length;

  /// Sepetteki toplam parça/paket sayısı (tartılı her paket 1 parça sayılır).
  int get totalPackageCount =>
      _lines.fold(0, (sum, l) => sum + (l.isWeighted ? 1 : l.quantity));

  int get subtotalKurus => _lines.fold(0, (sum, l) => sum + l.lineTotalKurus);

  /// Adetli ürün ekler; sepette zaten varsa adedini 1 artırır.
  void addUnitProduct(Product product) {
    for (final l in _lines) {
      if (!l.isWeighted && l.barcode == product.barcode) {
        l.quantity += 1;
        notifyListeners();
        return;
      }
    }
    _lines.add(SaleCartLine(
      lineId: _uuid.v4(),
      barcode: product.barcode,
      productName: product.name,
      isWeighted: false,
      quantity: 1,
      unitPriceKurus: product.sellingPriceKurus,
    ));
    notifyListeners();
  }

  /// Kiloluk (terazi) ürün ekler; her tartılı etiket kendi gramajıyla ayrı satır olur.
  void addWeightedProduct(Product product, int weightGrams) {
    if (weightGrams <= 0) return;
    _lines.add(SaleCartLine(
      lineId: _uuid.v4(),
      barcode: product.barcode,
      productName: product.name,
      isWeighted: true,
      quantity: weightGrams,
      unitPriceKurus: product.sellingPriceKurus,
    ));
    notifyListeners();
  }

  void incrementUnit(String lineId) {
    for (final l in _lines) {
      if (l.lineId == lineId && !l.isWeighted) {
        l.quantity += 1;
        notifyListeners();
        return;
      }
    }
  }

  void decrementUnit(String lineId) {
    for (var i = 0; i < _lines.length; i++) {
      final l = _lines[i];
      if (l.lineId == lineId && !l.isWeighted) {
        if (l.quantity <= 1) {
          _lines.removeAt(i);
        } else {
          l.quantity -= 1;
        }
        notifyListeners();
        return;
      }
    }
  }

  void removeLine(String lineId) {
    _lines.removeWhere((l) => l.lineId == lineId);
    notifyListeners();
  }

  void clear() {
    _lines.clear();
    notifyListeners();
  }

  (Sale, List<SaleItem>) toRecords({
    required PaymentMethod paymentMethod,
    required int finalTotalKurus,
    DateTime? now,
  }) {
    final saleId = _uuid.v4();
    final subtotal = subtotalKurus;
    final sale = Sale(
      id: saleId,
      saleDate: now ?? TrustedClock.now(),
      paymentMethod: paymentMethod,
      subtotalKurus: subtotal,
      finalTotalKurus: finalTotalKurus,
      priceAdjustmentKurus: finalTotalKurus - subtotal,
    );
    final items = [
      for (final l in _lines)
        SaleItem(
          id: _uuid.v4(),
          saleId: saleId,
          barcode: l.barcode,
          quantity: l.quantity,
          isWeighted: l.isWeighted,
          unitPriceKurus: l.unitPriceKurus,
          lineTotalKurus: l.lineTotalKurus,
        ),
    ];
    return (sale, items);
  }
}
