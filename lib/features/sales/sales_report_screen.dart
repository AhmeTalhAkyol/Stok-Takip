import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/day_cutoff_store.dart';
import '../../core/money.dart';
import '../../core/role_controller.dart';
import '../../core/scale_barcode.dart';
import '../../core/trusted_clock.dart';
import '../../data/expense_repository.dart';
import '../../data/sale_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';
import '../expenses/expenses_screen.dart';
import 'sales_report_formatter.dart';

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
  ExpenseSummary _expenseSummary = ExpenseSummary.empty;
  List<SaleHistoryItem> _sales = [];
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
    final sales = await saleRepo.listSales(from: from, to: to);
    var expenseSummary = ExpenseSummary.empty;
    if (mounted) {
      try {
        // Aylık raporda giderler ExpensesScreen ile birebir aynı takvim ayı aralığından alınır.
        final (expFrom, expTo) = _period == ReportPeriod.month
            ? (
                DateTime(activeMonth.year, activeMonth.month, 1),
                DateTime(
                  activeMonth.month == 12 ? activeMonth.year + 1 : activeMonth.year,
                  activeMonth.month == 12 ? 1 : activeMonth.month + 1,
                  1,
                ),
              )
            : (from, to);
        expenseSummary =
            await context.read<ExpenseRepository>().getSummary(from: expFrom, to: expTo);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _cutoff = cutoff;
      _months = months;
      _selectedMonth = activeMonth;
      _rangeFrom = from;
      _rangeTo = to;
      _summary = summary;
      _expenseSummary = expenseSummary;
      _sales = sales;
      _loading = false;
    });
  }

  Future<void> _openSaleDetail(SaleHistoryItem item) async {
    final saleRepo = context.read<SaleRepository>();
    final messenger = ScaffoldMessenger.of(context);
    SupabaseSyncService? sync;
    try {
      sync = context.read<SupabaseSyncService>();
    } catch (_) {}
    final details = await saleRepo.getSaleItems(item.sale.id);
    if (!mounted) return;

    final result = await showModalBottomSheet<({String action, Map<String, int> returns})>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) {
        final selected = <String, int>{};
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final sale = item.sale;
            final theme = Theme.of(ctx);
            final hasAnyPreviousReturn = details.any((d) => d.item.hasReturn);

            var selectedRefundKurus = 0;
            for (final d in details) {
              final q = selected[d.item.id] ?? 0;
              if (q > 0 && d.item.quantity > 0) {
                selectedRefundKurus +=
                    (d.item.lineTotalKurus * q + d.item.quantity ~/ 2) ~/ d.item.quantity;
              }
            }
            final hasSelected = selected.values.any((v) => v > 0);

            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Satış Detayı • ${DateFormat('dd.MM.yyyy HH:mm').format(sale.saleDate)}',
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      if (sale.isCancelled)
                        Chip(
                          label: const Text('İPTAL'),
                          backgroundColor: theme.colorScheme.errorContainer,
                          visualDensity: VisualDensity.compact,
                        )
                      else if (hasAnyPreviousReturn)
                        Chip(
                          label: const Text('KISMİ İADE'),
                          backgroundColor: theme.colorScheme.tertiaryContainer,
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                  Text(
                    '${sale.paymentSummary}  •  Tahsil edilen: ${Money.format(sale.finalTotalKurus, withSymbol: true)}'
                    '${sale.priceAdjustmentKurus == 0 ? '' : '  •  Fark: ${sale.priceAdjustmentKurus > 0 ? '+' : ''}${Money.format(sale.priceAdjustmentKurus, withSymbol: true)}'}',
                    style: theme.textTheme.bodySmall,
                  ),
                  if (!sale.isCancelled) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Kısmi iade için ürün adedini seçebilir veya tüm satışı iptal edebilirsiniz.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const Divider(height: 16),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 300),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: details.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final d = details[i];
                        final it = d.item;
                        final remaining = it.remainingQuantity;
                        final selQty = selected[it.id] ?? 0;
                        final canReturn = !sale.isCancelled && remaining > 0;

                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            d.productName,
                            style: it.isFullyReturned
                                ? const TextStyle(decoration: TextDecoration.lineThrough)
                                : null,
                          ),
                          subtitle: Text(
                            '${it.barcode}  •  '
                            '${ScaleBarcode.formatQuantity(it.quantity, isWeighted: it.isWeighted)}'
                            '${it.hasReturn ? '  •  İade edildi: ${ScaleBarcode.formatQuantity(it.returnedQuantity, isWeighted: it.isWeighted)}' : ''}'
                            '  •  ${Money.format(it.lineTotalKurus, withSymbol: true)}',
                          ),
                          trailing: !canReturn
                              ? Text(
                                  it.isFullyReturned
                                      ? 'İade'
                                      : Money.format(it.lineTotalKurus, withSymbol: true),
                                  style: it.isFullyReturned
                                      ? theme.textTheme.labelMedium
                                          ?.copyWith(color: theme.colorScheme.error)
                                      : null,
                                )
                              : it.isWeighted
                                  ? Checkbox(
                                      value: selQty > 0,
                                      onChanged: (checked) {
                                        setSheetState(() {
                                          if (checked == true) {
                                            selected[it.id] = remaining;
                                          } else {
                                            selected.remove(it.id);
                                          }
                                        });
                                      },
                                    )
                                  : Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.remove_circle_outline, size: 20),
                                          onPressed: selQty > 0
                                              ? () => setSheetState(() {
                                                    if (selQty <= 1) {
                                                      selected.remove(it.id);
                                                    } else {
                                                      selected[it.id] = selQty - 1;
                                                    }
                                                  })
                                              : null,
                                        ),
                                        Text(
                                          '$selQty/$remaining',
                                          style: theme.textTheme.labelLarge?.copyWith(
                                            color: selQty > 0 ? theme.colorScheme.error : null,
                                            fontWeight: selQty > 0 ? FontWeight.bold : null,
                                          ),
                                        ),
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.add_circle_outline, size: 20),
                                          onPressed: selQty < remaining
                                              ? () => setSheetState(() {
                                                    selected[it.id] = selQty + 1;
                                                  })
                                              : null,
                                        ),
                                      ],
                                    ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (!sale.isCancelled) ...[
                    if (hasSelected) ...[
                      Text(
                        'Seçili iade tutarı: ${Money.format(selectedRefundKurus, withSymbol: true)}',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.error,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        onPressed: () async {
                          final ok = await showDialog<bool>(
                            context: ctx,
                            builder: (dCtx) => AlertDialog(
                              title: const Text('Seçili ürünler iade edilsin mi?'),
                              content: Text(
                                'Seçili ürünlerin stokları geri eklenecek ve satış tutarından '
                                '${Money.format(selectedRefundKurus, withSymbol: true)} düşülecek.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dCtx, false),
                                  child: const Text('Vazgeç'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(dCtx, true),
                                  child: const Text('Seçilenleri İade Et'),
                                ),
                              ],
                            ),
                          );
                          if (ok == true && ctx.mounted) {
                            Navigator.pop(
                              ctx,
                              (action: 'partial', returns: Map<String, int>.from(selected)),
                            );
                          }
                        },
                        icon: const Icon(Icons.assignment_return_outlined),
                        label: const Text('Seçilenleri İade Et'),
                      ),
                      const SizedBox(height: 8),
                    ],
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: theme.colorScheme.error,
                      ),
                      onPressed: () async {
                        final ok = await showDialog<bool>(
                          context: ctx,
                          builder: (dCtx) => AlertDialog(
                            title: const Text('Tüm satış iptal / iade edilsin mi?'),
                            content: const Text(
                              'Bu satıştaki kalan tüm ürünlerin stokları otomatik geri eklenecek ve satış rapordan düşülecek.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(dCtx, false),
                                child: const Text('Vazgeç'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(dCtx, true),
                                child: const Text('Tümünü İptal Et'),
                              ),
                            ],
                          ),
                        );
                        if (ok == true && ctx.mounted) {
                          Navigator.pop(
                            ctx,
                            (action: 'cancel_all', returns: const <String, int>{}),
                          );
                        }
                      },
                      icon: const Icon(Icons.undo),
                      label: const Text('Tüm Satışı İptal Et'),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );

    if (result == null) return;
    if (result.action == 'cancel_all') {
      final didCancel = await saleRepo.cancelSale(item.sale.id);
      if (didCancel) {
        sync?.tryAutoSync();
        messenger.showSnackBar(
          const SnackBar(content: Text('Satış iptal edildi, stoklar geri eklendi.')),
        );
        await _load();
      }
    } else if (result.action == 'partial') {
      final res = await saleRepo.returnSaleItems(item.sale.id, result.returns);
      if (res.returnedAmountKurus > 0 || res.fullyCancelled) {
        sync?.tryAutoSync();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              res.fullyCancelled
                  ? 'Tüm kalemler iade edildi, satış iptal edildi ve stoklar geri eklendi.'
                  : 'Kısmi iade kaydedildi (${Money.format(res.returnedAmountKurus, withSymbol: true)}), stoklar geri eklendi.',
            ),
          ),
        );
        await _load();
      }
    }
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

  String _currentPeriodTitle() => switch (_period) {
        ReportPeriod.today => 'Gün Sonu Raporu',
        ReportPeriod.week => 'Son 7 Gün Satış Raporu',
        ReportPeriod.month => _selectedMonth == null
            ? 'Aylık Satış Raporu'
            : '${_formatSalesMonth(_selectedMonth!)} Satış Raporu',
      };

  Future<void> _shareReport() async {
    final s = _summary;
    final from = _rangeFrom;
    final to = _rangeTo;
    if (s == null || from == null || to == null) return;

    final isAdmin = isAdminRole(context, listen: false);
    final title = _currentPeriodTitle();
    final text = formatSalesReportText(
      periodTitle: title,
      from: from,
      to: to,
      summary: s,
      sales: _sales,
      includeProfit: isAdmin,
      totalExpensesKurus: isAdmin ? _expenseSummary.totalKurus : 0,
    );
    final messenger = ScaffoldMessenger.of(context);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Raporu Paylaş', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 340),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      text,
                      style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: text));
                        if (ctx.mounted) Navigator.pop(ctx);
                        messenger.showSnackBar(
                          const SnackBar(content: Text('Rapor metni panoya kopyalandı.')),
                        );
                      },
                      icon: const Icon(Icons.copy),
                      label: const Text('Kopyala'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        try {
                          await SharePlus.instance.share(
                            ShareParams(text: text, subject: 'Stok Takip — $title'),
                          );
                        } catch (_) {
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Paylaşım penceresi açılamadı. Metni Kopyala butonuyla paylaşabilirsiniz.',
                              ),
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.share),
                      label: Text(
                        !kIsWeb && Platform.isWindows
                            ? 'Paylaş'
                            : 'Paylaş (WhatsApp vb.)',
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = isAdminRole(context);
    final theme = Theme.of(context);
    final s = _summary;
    final df = DateFormat('dd.MM HH:mm');

    return Scaffold(
      appBar: AppBar(
        title: const Text('Satış & Gün Sonu Raporu'),
        actions: [
          IconButton(
            tooltip: 'Raporu Paylaş',
            icon: const Icon(Icons.share_outlined),
            onPressed: _loading || s == null ? null : _shareReport,
          ),
          if (isAdmin)
            IconButton(
              tooltip: 'Giderler & Masraflar',
              icon: const Icon(Icons.account_balance_wallet_outlined),
              onPressed: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ExpensesScreen()),
                );
                if (mounted) await _load();
              },
            ),
          if (isAdmin)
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
                      if (isAdmin)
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
                                  s.cashTotalKurus > 0
                                      ? 'Kart KDV hariç liste toplamı'
                                      : 'KDV hariç liste toplamı',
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
                                if (isAdmin && (s.totalCostKurus > 0 || _expenseSummary.totalKurus > 0)) ...[
                                  const Divider(height: 20),
                                  if (s.totalCostKurus > 0) ...[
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
                                          _expenseSummary.totalKurus > 0
                                              ? 'Brüt Satış Kârı'
                                              : 'Tahmini Net Kâr',
                                          '${profit > 0 ? '+' : ''}${Money.format(profit, withSymbol: true)}'
                                          '${pct == null ? '' : ' (${Money.formatProfitPercent(pct)})'}',
                                          color: profit >= 0
                                              ? Colors.green
                                              : theme.colorScheme.error,
                                          bold: _expenseSummary.totalKurus == 0,
                                        );
                                      },
                                    ),
                                  ],
                                  if (_expenseSummary.totalKurus > 0) ...[
                                    _row(
                                      'Dönem Giderleri (${_expenseSummary.count} kalem)',
                                      '-${Money.format(_expenseSummary.totalKurus, withSymbol: true)}',
                                      color: theme.colorScheme.error,
                                    ),
                                    if (s.totalCostKurus > 0)
                                      Builder(
                                        builder: (_) {
                                          final netAfterExp =
                                              s.estimatedProfitKurus - _expenseSummary.totalKurus;
                                          return _row(
                                            'Net Kâr (Giderler Sonrası)',
                                            '${netAfterExp > 0 ? '+' : ''}${Money.format(netAfterExp, withSymbol: true)}',
                                            color: netAfterExp >= 0
                                                ? Colors.green
                                                : theme.colorScheme.error,
                                            bold: true,
                                          );
                                        },
                                      ),
                                  ],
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
                                    if (isAdmin && item.totalCostKurus > 0)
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
                        const SizedBox(height: 16),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                          child: Text(
                            'Satış Geçmişi (${_sales.length} kayıt)',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        if (_sales.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(16),
                            child: Center(child: Text('Bu dönemde tekil satış kaydı yok.')),
                          )
                        else
                          for (final sh in _sales)
                            Card(
                              clipBehavior: Clip.antiAlias,
                              child: ListTile(
                                onTap: () => _openSaleDetail(sh),
                                leading: Icon(
                                  sh.sale.isCancelled
                                      ? Icons.cancel_outlined
                                      : switch (sh.sale.paymentMethod) {
                                          PaymentMethod.card => Icons.credit_card,
                                          PaymentMethod.split => Icons.call_split,
                                          PaymentMethod.cash => Icons.payments_outlined,
                                        },
                                  color: sh.sale.isCancelled ? theme.colorScheme.error : null,
                                ),
                                title: Text(
                                  '${DateFormat('dd.MM HH:mm').format(sh.sale.saleDate)}  •  ${sh.sale.paymentMethod.label}',
                                  style: sh.sale.isCancelled
                                      ? const TextStyle(decoration: TextDecoration.lineThrough)
                                      : null,
                                ),
                                subtitle: Text(
                                  sh.sale.isCancelled
                                      ? 'İPTAL / İADE EDİLDİ • ${sh.itemCount} kalem'
                                      : '${sh.itemCount} kalem'
                                          '${sh.sale.isSplitPayment ? '  •  ${sh.sale.paymentSummary}' : ''}'
                                          '${sh.sale.priceAdjustmentKurus == 0 ? '' : '  •  Fark: ${sh.sale.priceAdjustmentKurus > 0 ? '+' : ''}${Money.format(sh.sale.priceAdjustmentKurus, withSymbol: true)}'}',
                                ),
                                trailing: Text(
                                  Money.format(sh.sale.finalTotalKurus, withSymbol: true),
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    decoration: sh.sale.isCancelled
                                        ? TextDecoration.lineThrough
                                        : null,
                                    color: sh.sale.isCancelled ? theme.colorScheme.error : null,
                                  ),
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
