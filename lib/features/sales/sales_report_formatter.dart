import 'package:intl/intl.dart';

import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../domain/models.dart';

/// Gün sonu / haftalık / aylık satış raporunu WhatsApp ve metin paylaşımına
/// uygun, okunaklı Türkçe özet metne dönüştürür.
String formatSalesReportText({
  required String periodTitle,
  required DateTime from,
  required DateTime to,
  required SalesReportSummary summary,
  List<SaleHistoryItem> sales = const [],
  int topProductsLimit = 10,
  bool includeProfit = true,
  int totalExpensesKurus = 0,
}) {
  final df = DateFormat('dd.MM.yyyy HH:mm');
  final cancelledCount = sales.where((s) => s.sale.isCancelled).length;
  final buf = StringBuffer();

  buf.writeln('*Stok Takip — $periodTitle*');
  buf.writeln('Dönem: ${df.format(from)} – ${df.format(to)}');
  buf.writeln();

  if (summary.saleCount == 0 && cancelledCount == 0) {
    buf.writeln('Bu dönemde satış kaydı bulunmuyor.');
    return buf.toString().trimRight();
  }

  buf.writeln('*Genel Özet*');
  buf.writeln(
    '• Toplam Ciro: ${Money.format(summary.finalTotalKurus, withSymbol: true)} '
    '(${summary.saleCount} satış)',
  );
  buf.writeln('• Nakit: ${Money.format(summary.cashTotalKurus, withSymbol: true)}');
  buf.writeln('• Kredi Kartı: ${Money.format(summary.cardTotalKurus, withSymbol: true)}');

  if (summary.totalAdjustmentKurus != 0) {
    final sign = summary.totalAdjustmentKurus > 0 ? '+' : '';
    buf.writeln(
      '• Fiyat Farkı / Düzleme: $sign${Money.format(summary.totalAdjustmentKurus, withSymbol: true)} '
      '(${summary.adjustedSaleCount} satış)',
    );
  }
  if (cancelledCount > 0) {
    buf.writeln('• İptal Edilen Satış: $cancelledCount adet');
  }
  if (summary.totalVatKurus > 0) {
    final sortedRates = summary.vatByRate.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final breakdown = sortedRates
        .map((e) => '%${e.key}: ${Money.format(e.value, withSymbol: true)}')
        .join(', ');
    buf.writeln(
      '• KDV Toplamı: ${Money.format(summary.totalVatKurus, withSymbol: true)}'
      '${breakdown.isEmpty ? '' : ' ($breakdown)'}',
    );
  }
  if (includeProfit && summary.costedRevenueKurus > 0) {
    final grossProfit = summary.estimatedProfitKurus;
    final sign = grossProfit > 0 ? '+' : '';
    final note = summary.uncostedItemCount > 0
        ? ' (${summary.uncostedItemCount} kalem alışsız)'
        : '';
    if (totalExpensesKurus > 0) {
      buf.writeln(
        '• Brüt Satış Kârı: $sign${Money.format(grossProfit, withSymbol: true)}$note',
      );
      buf.writeln(
        '• Dönem Giderleri: -${Money.format(totalExpensesKurus, withSymbol: true)}',
      );
      final netProfit = grossProfit - totalExpensesKurus;
      final netSign = netProfit > 0 ? '+' : '';
      buf.writeln(
        '• Net Kâr (Giderler Sonrası): $netSign${Money.format(netProfit, withSymbol: true)}',
      );
    } else {
      buf.writeln(
        '• Tahmini Net Kâr: $sign${Money.format(grossProfit, withSymbol: true)}$note',
      );
    }
  } else if (includeProfit && totalExpensesKurus > 0) {
    buf.writeln(
      '• Dönem Giderleri: -${Money.format(totalExpensesKurus, withSymbol: true)}',
    );
  }

  if (summary.byProduct.isNotEmpty) {
    buf.writeln();
    final shown = summary.byProduct.take(topProductsLimit).toList();
    buf.writeln(
      summary.byProduct.length > topProductsLimit
          ? '*En Çok Satan Ürünler (İlk $topProductsLimit)*'
          : '*Satılan Ürünler*',
    );
    for (var i = 0; i < shown.length; i++) {
      final p = shown[i];
      final qty = ScaleBarcode.formatQuantity(p.totalQuantity, isWeighted: p.isWeighted);
      buf.writeln(
        '${i + 1}. ${p.productName} — $qty • ${Money.format(p.totalRevenueKurus, withSymbol: true)}',
      );
    }
    if (summary.byProduct.length > topProductsLimit) {
      buf.writeln('... ve ${summary.byProduct.length - topProductsLimit} ürün daha');
    }
  }

  return buf.toString().trimRight();
}
