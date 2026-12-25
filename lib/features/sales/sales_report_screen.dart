import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/day_cutoff_store.dart';
import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../core/trusted_clock.dart';
import '../../data/sale_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';

enum ReportPeriod { today, week, month }

const _salesMonthNamesTr = [
  'Ocak',
  'Şubat',
  'Mart',
  'Nisan',
  'Mayıs',
  'Haziran',
  'Temmuz',
  'Ağustos',
  'Eylül',
  'Ekim',
  'Kasım',
  'Aralık',
];

String _formatSalesMonth(({int year, int month}) ym) =>
    '${_salesMonthNamesTr[ym.month - 1]} ${ym.year}';

class SalesReportScreen extends StatefulWidget {
  const SalesReportScreen({super.key});

  @override
  State<SalesReportScreen> createState() => _SalesReportScreenState();
}

class _SalesReportScreenState extends State<SalesReportScreen> {
  ReportPeriod _period = ReportPeriod.today;
  DayCutoffSettings _cutoff = const DayCutoffSettings();
  ({int year, int month})? _selectedMonth;
  List<({int year, int month})> _months = const [];
  SalesReportSummary? _summary;
  DateTime? _rangeFrom;
  DateTime? _rangeTo;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  DateTime _monthStartFor(int year, int month, DayCutoffSettings cutoff) {
    final base = DateTime(year, month, 1, cutoff.cutoffHour, cutoff.cutoffMinute);
    return cutoff.cutoffHour >= 12 ? base.subtract(const Duration(days: 1)) : base;
  }

  (DateTime, DateTime) _rangeFor(
    ReportPeriod period,
    DayCutoffSettings cutoff,
    ({int year, int month}) selectedMonth,
  ) {
    final now = TrustedClock.now();
    final dayStart = cutoff.currentDayStart(now);
    final scheduledStart = cutoff.scheduledDayStart(now);
    final dayEnd = cutoff.currentDayEnd(now);
    return switch (period) {
      ReportPeriod.today => (dayStart, dayEnd),
      ReportPeriod.week => (scheduledStart.subtract(const Duration(days: 6)), dayEnd),
      ReportPeriod.month => (
          _monthStartFor(selectedMonth.year, selectedMonth.month, cutoff),
          _monthStartFor(
            selectedMonth.month == 12 ? selectedMonth.year + 1 : selectedMonth.year,
            selectedMonth.month == 12 ? 1 : selectedMonth.month + 1,
            cutoff,
          ),
        ),
    };
  }

  Future<void> _load() async {
    final saleRepo = context.read<SaleRepository>();
    final cutoffStore = context.read<DayCutoffStore>();
    setState(() => _loading = true);
    final cutoff = await cutoffStore.load();
    final now = TrustedClock.now();
    final businessDate = cutoff.cutoffHour >= 12
        ? cutoff.currentDayEnd(now)
        : cutoff.scheduledDayStart(now);
    final currentYm = (year: businessDate.year, month: businessDate.month);

    final dbMonths = await saleRepo.listAvailableMonths();
    final monthSet = <({int year, int month})>{...dbMonths};
    // Mevcut ay + önceki 5 ay her zaman seçilebilir olsun.
    for (var i = 0; i < 6; i++) {
      final d = DateTime(businessDate.year, businessDate.month - i, 1);
      monthSet.add((year: d.year, month: d.month));
    }
    final months = monthSet.toList()
      ..sort((a, b) {
        final y = b.year.compareTo(a.year);
        return y != 0 ? y : b.month.compareTo(a.month);
      });

    final activeMonth = _selectedMonth ?? currentYm;
    final (from, to) = _rangeFor(_period, cutoff, activeMonth);
    final summary = await saleRepo.getReport(from: from, to: to);
    if (!mounted) return;
    setState(() {
      _cutoff = cutoff;
      _months = months;
      _selectedMonth = activeMonth;
      _rangeFrom = from;
      _rangeTo = to;
      _summary = summary;
      _loading = false;
    });
  }

  Future<void> _refreshWithSync() async {
    SupabaseSyncService? sync;
    try {
      sync = context.read<SupabaseSyncService>();
    } catch (_) {}
    if (sync != null) {
      await sync.trySyncOnRefresh();
    }
    if (mounted) await _load();
  }

  Future<void> _openCutoffSettings() async {
    final store = context.read<DayCutoffStore>();
    final messenger = ScaffoldMessenger.of(context);
    var hour = _cutoff.cutoffHour;
    var minute = _cutoff.cutoffMinute;

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final timeStr =
              '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
          return AlertDialog(
            title: const Text('Gün Sonu Ayarları'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Gün sonu kesim saatini belirleyin (varsayılan 22:00: 22:00 sonrası satışlar sonraki güne sayılır).',
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await showTimePicker(
                      context: ctx,
                      initialTime: TimeOfDay(hour: hour, minute: minute),
                    );
                    if (picked != null) {
                      setDialogState(() {
                        hour = picked.hour;
                        minute = picked.minute;
                      });
                    }
                  },
                  icon: const Icon(Icons.schedule),
                  label: Text('Gün sonu saati: $timeStr'),
                ),
                const Divider(height: 24),
                const Text(
                  'Veya kasayı şu an kapatıp yeni gün sonu dönemini hemen başlatabilirsiniz:',
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: () => Navigator.pop(ctx, 'close_now'),
                  icon: const Icon(Icons.point_of_sale),
                  label: const Text('Şimdi Gün Sonu Kapat (Yeni Dönem)'),
                ),
                if (_cutoff.manualPeriodStart != null) ...[
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, 'clear_manual'),
                    child: const Text('Manuel gün sonunu sıfırla (saate dön)'),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç')),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, 'save_time'),
                child: const Text('Saati Kaydet'),
              ),
            ],
          );
        },
      ),
    );

    if (action == null || !mounted) return;
    if (action == 'save_time') {
      await store.save(DayCutoffSettings(
        cutoffHour: hour,
        cutoffMinute: minute,
        manualPeriodStart: null,
      ));
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Gün sonu saati ${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')} olarak ayarlandı.',
          ),
        ),
      );
    } else if (action == 'close_now') {
      await store.save(DayCutoffSettings(
        cutoffHour: _cutoff.cutoffHour,
        cutoffMinute: _cutoff.cutoffMinute,
        manualPeriodStart: TrustedClock.now(),
      ));
      messenger.showSnackBar(
        const SnackBar(content: Text('Gün sonu kapatıldı; yeni dönem başlatıldı.')),
      );
    } else if (action == 'clear_manual') {
      await store.save(DayCutoffSettings(
        cutoffHour: _cutoff.cutoffHour,
        cutoffMinute: _cutoff.cutoffMinute,
        manualPeriodStart: null,
      ));
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = _summary;
    final df = DateFormat('dd.MM HH:mm');

    return Scaffold(
      appBar: AppBar(
        title: const Text('Satış & Gün Sonu Raporu'),
        actions: [
          IconButton(
            tooltip: 'Gün Sonu Ayarları',
            icon: const Icon(Icons.schedule),
            onPressed: _openCutoffSettings,
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: SegmentedButton<ReportPeriod>(
                  segments: const [
                    ButtonSegment(value: ReportPeriod.today, label: Text('Gün Sonu')),
                    ButtonSegment(value: ReportPeriod.week, label: Text('Son 7 Gün')),
                    ButtonSegment(value: ReportPeriod.month, label: Text('Aylık')),
                  ],
                  selected: {_period},
                  onSelectionChanged: (sel) {
                    setState(() => _period = sel.first);
                    _load();
                  },
                ),
              ),
              if (_period == ReportPeriod.month && _months.isNotEmpty)
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: [
                      for (final ym in _months)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(_formatSalesMonth(ym)),
                            selected: _selectedMonth == ym,
                            onSelected: (_) {
                              setState(() => _selectedMonth = ym);
                              _load();
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              if (_rangeFrom != null && _rangeTo != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Dönem: ${df.format(_rangeFrom!)} → ${df.format(_rangeTo!)}'
                          ' (kesim: ${_cutoff.formattedCutoff})',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _openCutoffSettings,
                        icon: const Icon(Icons.tune, size: 16),
                        label: const Text('Ayarla'),
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      ),
                    ],
                  ),
                ),
              if (_loading) const LinearProgressIndicator(),
              if (s != null)
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _refreshWithSync,
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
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
                                  'KDV hariç liste toplamı',
                                  Money.format(s.netSubtotalKurus, withSymbol: true),
                                ),
                                _row(
                                  'Toplam KDV (Kredi Kartı)',
                                  Money.format(s.totalVatKurus, withSymbol: true),
                                  bold: true,
                                ),
                                for (final entry in (s.vatByRate.entries.toList()
                                  ..sort((a, b) => a.key.compareTo(b.key))))
                                  _row(
                                    '  • %${entry.key} KDV',
                                    Money.format(entry.value, withSymbol: true),
                                  ),
                                _row(
                                  'KDV dahil liste toplamı',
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
                                if (s.totalCostKurus > 0) ...[
                                  const Divider(height: 20),
                                  _row(
                                    'Toplam maliyet (alış)',
                                    Money.format(s.totalCostKurus, withSymbol: true),
                                  ),
                                  Builder(
                                    builder: (_) {
                                      final profit = s.estimatedProfitKurus;
                                      final pct = Money.profitPercent(
                                        s.totalCostKurus,
                                        s.costedRevenueKurus + s.totalAdjustmentKurus,
                                      );
                                      return _row(
                                        'Tahmini Net Kâr',
                                        '${profit > 0 ? '+' : ''}${Money.format(profit, withSymbol: true)}'
                                        '${pct == null ? '' : ' (${Money.formatProfitPercent(pct)})'}',
                                        color: profit >= 0
                                            ? Colors.green
                                            : theme.colorScheme.error,
                                        bold: true,
                                      );
                                    },
                                  ),
                                  if (s.uncostedItemCount > 0)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Text(
                                        'Not: ${s.uncostedItemCount} satırda alış fiyatı girilmediği için kâr hesabına dahil edilmedi.',
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ),
                                ],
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
                                    if (item.totalCostKurus > 0)
                                      Text(
                                        'Kâr: ${item.profitKurus > 0 ? '+' : ''}'
                                        '${Money.format(item.profitKurus, withSymbol: true)}',
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          color: item.profitKurus >= 0
                                              ? Colors.green
                                              : theme.colorScheme.error,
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
