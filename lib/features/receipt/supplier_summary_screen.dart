import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../core/trusted_clock.dart';
import '../../data/receipt_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';

const _monthNames = [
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

/// Tedarikçi bazlı aylık veya toplam alım özeti ekranı.
class SupplierSummaryScreen extends StatefulWidget {
  const SupplierSummaryScreen({super.key});

  @override
  State<SupplierSummaryScreen> createState() => _SupplierSummaryScreenState();
}

class _SupplierSummaryScreenState extends State<SupplierSummaryScreen> {
  ({int year, int month})? _selectedMonth;
  List<({int year, int month})> _months = const [];
  List<SupplierSummary> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = context.read<ReceiptRepository>();
    setState(() => _loading = true);
    final now = TrustedClock.now();
    final currentYm = (year: now.year, month: now.month);
    final dbMonths = await repo.listAvailableMonths();
    final months = <({int year, int month})>{currentYm, ...dbMonths}.toList()
      ..sort((a, b) {
        final y = b.year.compareTo(a.year);
        return y != 0 ? y : b.month.compareTo(a.month);
      });
    final items = await repo.listSupplierSummaries(
      year: _selectedMonth?.year,
      month: _selectedMonth?.month,
    );
    if (!mounted) return;
    setState(() {
      _months = months;
      _items = items;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final grandTotal = _items.fold<int>(0, (s, e) => s + e.totalAmountKurus);
    final docTotal = _items.fold<int>(0, (s, e) => s + e.totalDocumentCount);

    return Scaffold(
      appBar: AppBar(title: const Text('Tedarikçi Özeti')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              if (_months.isNotEmpty)
                SizedBox(
                  height: 48,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: const Text('Tümü'),
                          selected: _selectedMonth == null,
                          onSelected: (_) {
                            setState(() => _selectedMonth = null);
                            _load();
                          },
                        ),
                      ),
                      for (final ym in _months)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text('${_monthNames[ym.month - 1]} ${ym.year}'),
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
              if (!_loading && _items.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  child: Card(
                    color: theme.colorScheme.secondaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _selectedMonth == null
                                      ? 'Toplam Alım'
                                      : '${_monthNames[_selectedMonth!.month - 1]} ${_selectedMonth!.year} Alım Toplamı',
                                  style: theme.textTheme.labelMedium,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  Money.format(grandTotal, withSymbol: true),
                                  style: theme.textTheme.headlineSmall?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text('${_items.length} tedarikçi',
                                  style: theme.textTheme.titleSmall),
                              Text('$docTotal belge', style: theme.textTheme.bodySmall),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : RefreshIndicator(
                        onRefresh: () async {
                          try {
                            await context.read<SupabaseSyncService>().trySyncOnRefresh();
                          } catch (_) {}
                          await _load();
                        },
                        child: _items.isEmpty
                            ? ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                children: const [
                                  SizedBox(height: 120),
                                  Center(child: Text('Bu dönem için tedarikçi kaydı yok.')),
                                ],
                              )
                            : ListView.separated(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                                itemCount: _items.length,
                                separatorBuilder: (_, _) => const SizedBox(height: 6),
                                itemBuilder: (_, i) {
                                  final s = _items[i];
                                  final pct = grandTotal > 0
                                      ? ((s.totalAmountKurus * 100) / grandTotal)
                                          .toStringAsFixed(0)
                                      : '0';
                                  final parts = <String>[
                                    if (s.invoiceCount > 0) '${s.invoiceCount} fatura',
                                    if (s.receiptCount > 0) '${s.receiptCount} fiş',
                                    'Son: ${DateFormat('dd.MM.yyyy').format(s.lastReceiptDate)}',
                                  ];
                                  return Card(
                                    child: ListTile(
                                      leading: CircleAvatar(
                                        child: Text(
                                          s.supplierName.isEmpty
                                              ? '?'
                                              : s.supplierName.substring(0, 1).toUpperCase(),
                                        ),
                                      ),
                                      title: Text(s.supplierName,
                                          style: theme.textTheme.titleMedium),
                                      subtitle: Text(parts.join('  •  ')),
                                      trailing: Column(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        crossAxisAlignment: CrossAxisAlignment.end,
                                        children: [
                                          Text(
                                            Money.format(s.totalAmountKurus, withSymbol: true),
                                            style: theme.textTheme.titleSmall?.copyWith(
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          Text('%$pct', style: theme.textTheme.bodySmall),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
