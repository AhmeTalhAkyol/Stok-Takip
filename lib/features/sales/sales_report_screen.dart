import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../data/sale_repository.dart';
import '../../domain/models.dart';

enum ReportPeriod { today, week, month }

class SalesReportScreen extends StatefulWidget {
  const SalesReportScreen({super.key});

  @override
  State<SalesReportScreen> createState() => _SalesReportScreenState();
}

class _SalesReportScreenState extends State<SalesReportScreen> {
  ReportPeriod _period = ReportPeriod.today;
  SalesReportSummary? _summary;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  (DateTime, DateTime) _rangeFor(ReportPeriod period) {
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final tomorrowStart = todayStart.add(const Duration(days: 1));
    return switch (period) {
      ReportPeriod.today => (todayStart, tomorrowStart),
      ReportPeriod.week => (todayStart.subtract(const Duration(days: 6)), tomorrowStart),
      ReportPeriod.month => (DateTime(now.year, now.month, 1), tomorrowStart),
    };
  }

  Future<void> _load() async {
    final repo = context.read<SaleRepository>();
    setState(() => _loading = true);
    final (from, to) = _rangeFor(_period);
    final summary = await repo.getReport(from: from, to: to);
    if (!mounted) return;
    setState(() {
      _summary = summary;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = _summary;

    return Scaffold(
      appBar: AppBar(title: const Text('Satış & Gün Sonu Raporu')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: SegmentedButton<ReportPeriod>(
                  segments: const [
                    ButtonSegment(value: ReportPeriod.today, label: Text('Bugün')),
                    ButtonSegment(value: ReportPeriod.week, label: Text('Son 7 Gün')),
                    ButtonSegment(value: ReportPeriod.month, label: Text('Bu Ay')),
                  ],
                  selected: {_period},
                  onSelectionChanged: (sel) {
                    setState(() => _period = sel.first);
                    _load();
                  },
                ),
              ),
              if (_loading) const LinearProgressIndicator(),
              if (s != null)
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                      children: [
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Net Ciro (${s.saleCount} satış)',
                                  style: theme.textTheme.labelLarge,
                                ),
                                Text(
                                  Money.format(s.finalTotalKurus, withSymbol: true),
                                  style: theme.textTheme.headlineMedium,
                                ),
                                const Divider(height: 20),
                                _row('Nakit', Money.format(s.cashTotalKurus, withSymbol: true)),
                                _row('Kredi Kartı', Money.format(s.cardTotalKurus, withSymbol: true)),
                                const Divider(height: 20),
                                _row(
                                  'Liste toplamı',
                                  Money.format(s.subtotalKurus, withSymbol: true),
                                ),
                                _row(
                                  'Toplam fiyat değişikliği (${s.adjustedSaleCount} satış)',
                                  '${s.totalAdjustmentKurus > 0 ? '+' : ''}'
                                  '${Money.format(s.totalAdjustmentKurus, withSymbol: true)}',
                                  color: s.totalAdjustmentKurus != 0
                                      ? theme.colorScheme.error
                                      : null,
                                  bold: true,
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                          child: Text(
                            'Ürün Bazında Satışlar (Kg / Adet)',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        if (s.byProduct.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(24),
                            child: Center(child: Text('Bu dönemde satış kaydı yok.')),
                          )
                        else
                          for (final item in s.byProduct)
                            Card(
                              child: ListTile(
                                title: Text(item.productName),
                                subtitle: Text(item.barcode),
                                trailing: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      ScaleBarcode.formatQuantity(
                                        item.totalQuantity,
                                        isWeighted: item.isWeighted,
                                      ),
                                      style: theme.textTheme.titleMedium,
                                    ),
                                    Text(
                                      Money.format(item.totalRevenueKurus, withSymbol: true),
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(String label, String value, {Color? color, bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            Text(
              value,
              style: TextStyle(
                color: color,
                fontWeight: bold ? FontWeight.bold : null,
              ),
            ),
          ],
        ),
      );
}
