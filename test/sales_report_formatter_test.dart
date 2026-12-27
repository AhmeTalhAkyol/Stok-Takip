import 'package:flutter_test/flutter_test.dart';
import 'package:stok_takip/domain/models.dart';
import 'package:stok_takip/features/sales/sales_report_formatter.dart';

void main() {
  test('formatSalesReportText ciro, odeme, kar, iptal ve urun listesini dogru formatlar', () {
    const summary = SalesReportSummary(
      saleCount: 5,
      subtotalKurus: 150000,
      finalTotalKurus: 145000,
      totalAdjustmentKurus: -5000,
      adjustedSaleCount: 1,
      cashTotalKurus: 80000,
      cardTotalKurus: 65000,
      totalVatKurus: 644,
      vatByRate: {1: 644},
      totalCostKurus: 100000,
      costedRevenueKurus: 150000,
      uncostedItemCount: 0,
      byProduct: [
        ProductSalesSummary(
          barcode: '2701402',
          productName: 'Biber Salcasi Tatli KG',
          isWeighted: true,
          totalQuantity: 2500,
          totalRevenueKurus: 37500,
          totalCostKurus: 25000,
        ),
        ProductSalesSummary(
          barcode: '8690001',
          productName: 'Ihlamur 100GR',
          isWeighted: false,
          totalQuantity: 4,
          totalRevenueKurus: 20000,
          totalCostKurus: 12000,
        ),
      ],
    );

    final sales = [
      SaleHistoryItem(
        sale: Sale(
          id: 's-cancel',
          saleDate: DateTime(2026, 12, 27, 13, 0),
          paymentMethod: PaymentMethod.cash,
          subtotalKurus: 5000,
          finalTotalKurus: 5000,
          priceAdjustmentKurus: 0,
          isCancelled: true,
        ),
        itemCount: 1,
      ),
    ];

    final text = formatSalesReportText(
      periodTitle: 'Gün Sonu Raporu',
      from: DateTime(2026, 12, 26, 22, 0),
      to: DateTime(2026, 12, 27, 22, 0),
      summary: summary,
      sales: sales,
    );

    expect(text, contains('*Stok Takip — Gün Sonu Raporu*'));
    expect(text, contains('1.450,00 ₺ (5 satış)'));
    expect(text, contains('Nakit: 800,00 ₺'));
    expect(text, contains('Kredi Kartı: 650,00 ₺'));
    expect(text, contains('-50,00 ₺ (1 satış)'));
    expect(text, contains('İptal Edilen Satış: 1 adet'));
    expect(text, contains('Tahmini Net Kâr: +450,00 ₺'));
    expect(text, contains('1. Biber Salcasi Tatli KG — 2,500 kg • 375,00 ₺'));
    expect(text, contains('2. Ihlamur 100GR — 4 ad. • 200,00 ₺'));
  });

  test('formatSalesReportText bos donemde temiz mesaj dondurur', () {
    const empty = SalesReportSummary(
      saleCount: 0,
      subtotalKurus: 0,
      finalTotalKurus: 0,
      totalAdjustmentKurus: 0,
      adjustedSaleCount: 0,
      cashTotalKurus: 0,
      cardTotalKurus: 0,
      byProduct: [],
    );

    final text = formatSalesReportText(
      periodTitle: 'Aralık 2026 Satış Raporu',
      from: DateTime(2026, 12, 1),
      to: DateTime(2027, 1, 1),
      summary: empty,
    );

    expect(text, contains('Bu dönemde satış kaydı bulunmuyor.'));
  });
}
