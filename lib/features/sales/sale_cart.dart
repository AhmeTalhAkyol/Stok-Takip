import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../core/money.dart';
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
    this.vatRate = 1,
  });

  final String lineId;
  final String barcode;
  final String productName;
  final bool isWeighted;

  /// Adetli üründe adet, kiloluk üründe gram.
  int quantity;

  /// KDV HARİÇ birim fiyat (adetli: ₺/adet, kiloluk: ₺/kg kuruş).
  int unitPriceKurus;

  /// Ürünün KDV oranı (0, 1, 10, 20).
  int vatRate;

  /// KDV DAHİL birim fiyat (adetli: ₺/adet, kiloluk: ₺/kg kuruş).
  int get grossUnitPriceKurus => Money.addVat(unitPriceKurus, vatRate);

  /// KDV dahil satır toplamı (müşterinin ödeyeceği tutar, kuruş).
  /// Önce KDV dahil birim fiyattan hesaplanır ki 1 adedi 40,00 ₺ olan üründen
  /// 2 adet alındığında KDV hariç yuvarlama farkıyla 79,99 ₺ çıkmasın.
  int get lineTotalKurus => isWeighted
      ? ScaleBarcode.lineTotalKurus(quantity, grossUnitPriceKurus)
      : quantity * grossUnitPriceKurus;

  /// Satır KDV tutarı (kuruş).
  int get vatKurus => Money.vatFromGross(lineTotalKurus, vatRate);

  /// KDV hariç satır toplamı (kuruş).
  int get netLineTotalKurus => lineTotalKurus - vatKurus;

  SaleCartLine clone() => SaleCartLine(
        lineId: lineId,
        barcode: barcode,
        productName: productName,
        isWeighted: isWeighted,
        quantity: quantity,
        unitPriceKurus: unitPriceKurus,
        vatRate: vatRate,
      );
}

/// Askıya alınmış (bekletilen) satış sepeti.
class HeldCart {
  HeldCart({
    required this.id,
    required this.heldAt,
    required this.lines,
    required this.totalKurus,
    required this.totalPackageCount,
  });

  final String id;
  final DateTime heldAt;
  final List<SaleCartLine> lines;
  final int totalKurus;
  final int totalPackageCount;

  String get previewLabel {
    final names = lines.map((l) => l.productName).take(2).join(', ');
    return lines.length > 2 ? '$names +${lines.length - 2}' : names;
  }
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

  /// KDV hariç ara toplam (kuruş).
  int get netSubtotalKurus => _lines.fold(0, (sum, l) => sum + l.netLineTotalKurus);

  /// Toplam KDV tutarı (kuruş).
  int get totalVatKurus => _lines.fold(0, (sum, l) => sum + l.vatKurus);

  /// KDV oranına göre KDV dağılımı (ör. {1: 150, 20: 2000}).
  Map<int, int> get vatBreakdown {
    final map = <int, int>{};
    for (final l in _lines) {
      if (l.vatKurus > 0) {
        map[l.vatRate] = (map[l.vatRate] ?? 0) + l.vatKurus;
      }
    }
    return map;
  }

  /// KDV dahil liste toplamı (kuruş).
  int get subtotalKurus => _lines.fold(0, (sum, l) => sum + l.lineTotalKurus);

  /// Adetli ürün ekler; sepette aynı fiyat ve KDV ile zaten varsa adedini 1 artırır.
  void addUnitProduct(Product product) {
    for (final l in _lines) {
      if (!l.isWeighted &&
          l.barcode == product.barcode &&
          l.unitPriceKurus == product.sellingPriceKurus &&
          l.vatRate == product.vatRate) {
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
      vatRate: product.vatRate,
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
      vatRate: product.vatRate,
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

  /// Sepetteki bir satırın miktar/gramaj, KDV hariç birim fiyat ve/veya KDV oranını günceller.
  /// [quantity] <= 0 verilirse satır sepetten kaldırılır.
  void updateLine(
    String lineId, {
    int? quantity,
    int? unitPriceKurus,
    int? vatRate,
  }) {
    final idx = _lines.indexWhere((l) => l.lineId == lineId);
    if (idx < 0) return;
    if (quantity != null && quantity <= 0) {
      _lines.removeAt(idx);
      notifyListeners();
      return;
    }
    final line = _lines[idx];
    if (quantity != null) line.quantity = quantity;
    if (unitPriceKurus != null && unitPriceKurus >= 0) {
      line.unitPriceKurus = unitPriceKurus;
    }
    if (vatRate != null) line.vatRate = vatRate;
    notifyListeners();
  }

  void clear() {
    _lines.clear();
    notifyListeners();
  }

  /// Mevcut sepeti beklemeye alır (kopyasını döndürür) ve aktif sepeti temizler.
  HeldCart park({DateTime? now}) {
    final held = HeldCart(
      id: _uuid.v4(),
      heldAt: now ?? TrustedClock.now(),
      lines: [for (final l in _lines) l.clone()],
      totalKurus: subtotalKurus,
      totalPackageCount: totalPackageCount,
    );
    _lines.clear();
    notifyListeners();
    return held;
  }

  /// Bekletilen sepeti aktif sepete geri yükler.
  void restore(HeldCart held) {
    _lines
      ..clear()
      ..addAll(held.lines.map((l) => l.clone()));
    notifyListeners();
  }

  (Sale, List<SaleItem>) toRecords({
    required PaymentMethod paymentMethod,
    required int finalTotalKurus,
    int? cashAmountKurus,
    int? cardAmountKurus,
    DateTime? now,
  }) {
    final saleId = _uuid.v4();
    int resolvedCash;
    int resolvedCard;
    PaymentMethod resolvedMethod = paymentMethod;

    if (paymentMethod == PaymentMethod.split) {
      resolvedCash = (cashAmountKurus ?? 0).clamp(0, finalTotalKurus);
      resolvedCard = (cardAmountKurus ?? (finalTotalKurus - resolvedCash)).clamp(0, finalTotalKurus);
      if (resolvedCash + resolvedCard != finalTotalKurus) {
        resolvedCard = finalTotalKurus - resolvedCash;
      }
      if (resolvedCash == 0 && resolvedCard > 0) {
        resolvedMethod = PaymentMethod.card;
      } else if (resolvedCard == 0) {
        resolvedMethod = PaymentMethod.cash;
      }
    } else if (paymentMethod == PaymentMethod.card) {
      resolvedCash = 0;
      resolvedCard = finalTotalKurus;
    } else {
      resolvedCash = finalTotalKurus;
      resolvedCard = 0;
    }

    // Satış tutarı Nakit de olsa Kredi Kartı da olsa her zaman KDV dahil fiyattan hesaplanır;
    // Nakit satışlar gün sonu KDV toplamına dahil edilmez (vatKurus = 0).
    // Parçalı ödemede KDV, Kredi Kartı ile ödenen pay oranında yansıtılır.
    final subtotal = subtotalKurus;
    final sale = Sale(
      id: saleId,
      saleDate: now ?? TrustedClock.now(),
      paymentMethod: resolvedMethod,
      subtotalKurus: subtotal,
      finalTotalKurus: finalTotalKurus,
      priceAdjustmentKurus: finalTotalKurus - subtotal,
      cashAmountKurus: resolvedCash,
      cardAmountKurus: resolvedCard,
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
          vatRate: resolvedCard == 0 ? 0 : l.vatRate,
          vatKurus: resolvedCard == 0
              ? 0
              : (resolvedCash == 0 || finalTotalKurus <= 0
                  ? l.vatKurus
                  : (l.vatKurus * resolvedCard + finalTotalKurus ~/ 2) ~/ finalTotalKurus),
        ),
    ];
    return (sale, items);
  }
}
