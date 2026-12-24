import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../core/trusted_clock.dart';
import '../../data/receipt_repository.dart';
import '../../domain/models.dart';

enum _DocFilter { all, receipt, invoice }

const _monthNamesTr = [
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

String _formatMonthLabel(({int year, int month}) ym) =>
    '${_monthNamesTr[ym.month - 1]} ${ym.year}';

class ReceiptHistoryScreen extends StatefulWidget {
  const ReceiptHistoryScreen({super.key, this.refreshTick = 0});

  /// Sekmeye her geçildiğinde artırılarak listenin güncel kalmasını sağlar.
  final int refreshTick;

  @override
  State<ReceiptHistoryScreen> createState() => _ReceiptHistoryScreenState();
}

class _ReceiptHistoryScreenState extends State<ReceiptHistoryScreen> {
  final _search = TextEditingController();
  Timer? _debounce;
  _DocFilter _filter = _DocFilter.all;
  late ({int year, int month})? _selectedMonth = () {
    final now = TrustedClock.now();
    return (year: now.year, month: now.month);
  }();
  List<({int year, int month})> _months = const [];
  List<ReceiptSummary> _items = [];
  InvoiceVatSummary? _invoiceVat;
  bool _loading = true;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ReceiptHistoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTick != widget.refreshTick) {
      _load();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _load);
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    final repo = context.read<ReceiptRepository>();
    setState(() => _loading = true);
    final docType = switch (_filter) {
      _DocFilter.all => null,
      _DocFilter.receipt => ReceiptType.receipt,
      _DocFilter.invoice => ReceiptType.invoice,
    };
    final now = TrustedClock.now();
    final currentYm = (year: now.year, month: now.month);
    final dbMonths = await repo.listAvailableMonths();
    final months = <({int year, int month})>{currentYm, ...dbMonths}.toList()
      ..sort((a, b) {
        final y = b.year.compareTo(a.year);
        return y != 0 ? y : b.month.compareTo(a.month);
      });

    final sel = _selectedMonth;
    final items = await repo.listReceipts(
      query: _search.text,
      docType: docType,
      year: sel?.year,
      month: sel?.month,
    );
    final vatSummary = await repo.getInvoiceVatSummary(
      year: sel?.year,
      month: sel?.month,
    );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _months = months;
      _items = items;
      _invoiceVat = vatSummary;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final inv = _invoiceVat;
    return Scaffold(
      appBar: AppBar(title: const Text('Fiş / Fatura')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                child: TextField(
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  onChanged: _onSearchChanged,
                  onSubmitted: (_) => _load(),
                  decoration: InputDecoration(
                    hintText: 'Tedarikçi veya fiş/fatura no ara',
                    prefixIcon: const Icon(Icons.search),
                    border: const OutlineInputBorder(),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _search.clear();
                              _load();
                            },
                          ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: SegmentedButton<_DocFilter>(
                  segments: const [
                    ButtonSegment(value: _DocFilter.all, label: Text('Tümü')),
                    ButtonSegment(value: _DocFilter.receipt, label: Text('Fişler')),
                    ButtonSegment(value: _DocFilter.invoice, label: Text('Faturalar')),
                  ],
                  selected: {_filter},
                  onSelectionChanged: (s) {
                    setState(() => _filter = s.first);
                    _load();
                  },
                ),
              ),
              if (_months.isNotEmpty)
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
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
                            label: Text(_formatMonthLabel(ym)),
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
              if (inv != null && inv.invoiceCount > 0 && _filter != _DocFilter.receipt)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: _InvoiceVatCard(
                    summary: inv,
                    periodLabel: _selectedMonth == null ? 'Tümü' : _formatMonthLabel(_selectedMonth!),
                  ),
                ),
              if (_items.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                  child: Row(
                    children: [
                      Text(
                        '${_items.length} belge',
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                      const Spacer(),
                      Text(
                        'Dönem toplamı: ${Money.format(_items.fold(0, (s, e) => s + e.receipt.totalAmountKurus), withSymbol: true)}',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ],
                  ),
                ),
              if (_loading) const LinearProgressIndicator(),
              Expanded(child: _buildBody()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (!_loading && _items.isEmpty) {
      final hasQuery = _search.text.trim().isNotEmpty;
      final emptyMsg = switch (_filter) {
        _DocFilter.receipt => 'Henüz kaydedilmiş fiş yok.',
        _DocFilter.invoice => 'Henüz kaydedilmiş fatura yok.',
        _DocFilter.all => 'Henüz kaydedilmiş fiş veya fatura yok.',
      };
      return Center(
        child: Text(
          hasQuery ? '"${_search.text.trim()}" için kayıt bulunamadı.' : emptyMsg,
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 88),
        itemCount: _items.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final summary = _items[i];
          return _ReceiptCard(
            summary: summary,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => ReceiptDetailScreen(summary: summary),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _InvoiceVatCard extends StatelessWidget {
  const _InvoiceVatCard({required this.summary, required this.periodLabel});
  final InvoiceVatSummary summary;
  final String periodLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rates = summary.vatByRate.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    return Card(
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Faturalar Toplam KDV • $periodLabel (${summary.invoiceCount} fatura)',
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                Text(
                  Money.format(summary.totalVatKurus, withSymbol: true),
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'KDV hariç: ${Money.format(summary.totalNetKurus, withSymbol: true)}  •  '
              'KDV dahil: ${Money.format(summary.totalGrossKurus, withSymbol: true)}'
              '${rates.isEmpty ? '' : '  •  ${rates.map((e) => '%${e.key}: ${Money.format(e.value, withSymbol: true)}').join(', ')}'}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _ReceiptCard extends StatelessWidget {
  const _ReceiptCard({required this.summary, required this.onTap});
  final ReceiptSummary summary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final r = summary.receipt;
    final theme = Theme.of(context);
    final diff = summary.differenceKurus;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: r.isInvoice
                                ? theme.colorScheme.primaryContainer
                                : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            r.docType.label,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: r.isInvoice
                                  ? theme.colorScheme.onPrimaryContainer
                                  : theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            r.supplierName,
                            style: theme.textTheme.titleMedium,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${DateFormat('dd.MM.yyyy').format(r.receiptDate)}'
                      '${r.receiptNo == null ? '' : '  •  No: ${r.receiptNo}'}',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${summary.lineCount} kalem  •  ${summary.totalQuantity} adet'
                      '${r.isInvoice ? '  •  KDV: ${Money.format(summary.totalVatKurus, withSymbol: true)}' : ''}',
                      style: theme.textTheme.labelMedium,
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    Money.format(r.totalAmountKurus, withSymbol: true),
                    style: theme.textTheme.titleMedium,
                  ),
                  if (diff != 0)
                    Text(
                      'Fark: ${diff > 0 ? '+' : ''}${Money.format(diff, withSymbol: true)}',
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.error),
                    ),
                ],
              ),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}

class ReceiptDetailScreen extends StatefulWidget {
  const ReceiptDetailScreen({super.key, required this.summary});
  final ReceiptSummary summary;

  @override
  State<ReceiptDetailScreen> createState() => _ReceiptDetailScreenState();
}

class _ReceiptDetailScreenState extends State<ReceiptDetailScreen> {
  late Future<List<ReceiptEntryDetail>> _future;

  @override
  void initState() {
    super.initState();
    _future = context.read<ReceiptRepository>().getEntries(widget.summary.receipt.id);
  }

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    final r = summary.receipt;
    final theme = Theme.of(context);
    final diff = summary.differenceKurus;

    return Scaffold(
      appBar: AppBar(title: Text('${r.docType.label}: ${r.supplierName}')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Material(
                color: theme.colorScheme.surfaceContainerLow,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Belge: ${r.docType.label}  •  Tarih: ${DateFormat('dd.MM.yyyy').format(r.receiptDate)}'
                              '${r.receiptNo == null ? '' : '  •  No: ${r.receiptNo}'}',
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${summary.lineCount} kalem  •  ${summary.totalQuantity} adet'
                              '${r.isInvoice ? '' : '  •  KDV\'siz'}',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: FutureBuilder<List<ReceiptEntryDetail>>(
                  future: _future,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snapshot.hasError) {
                      return Center(child: Text('Satırlar yüklenemedi: ${snapshot.error}'));
                    }
                    final entries = snapshot.data ?? const [];
                    if (entries.isEmpty) {
                      return const Center(child: Text('Bu belgede satır bulunamadı.'));
                    }
                    var totalVatKurus = 0;
                    final vatByRate = <int, int>{};
                    if (r.isInvoice) {
                      for (final item in entries) {
                        final vat = item.entry.vatFor(isWeighted: item.isWeighted);
                        totalVatKurus += vat;
                        if (vat > 0) {
                          vatByRate[item.entry.vatRate] =
                              (vatByRate[item.entry.vatRate] ?? 0) + vat;
                        }
                      }
                    }
                    final netTotalKurus = summary.computedTotalKurus - totalVatKurus;
                    final vatRatesSorted = vatByRate.entries.toList()
                      ..sort((a, b) => a.key.compareTo(b.key));

                    return Column(
                      children: [
                        Expanded(
                          child: ListView.separated(
                            itemCount: entries.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final item = entries[i];
                              final e = item.entry;
                              final vat = r.isInvoice ? e.vatFor(isWeighted: item.isWeighted) : 0;
                              return ListTile(
                                title: Text(item.productName),
                                subtitle: Text(
                                  '${e.barcode}  •  '
                                  '${ScaleBarcode.formatQuantity(e.quantity, isWeighted: item.isWeighted)} × '
                                  '${Money.format(e.unitPurchasePriceKurus, withSymbol: true)}'
                                  '${item.isWeighted ? '/kg' : ''}'
                                  '${r.isInvoice && e.vatRate > 0 ? '  •  KDV %${e.vatRate} (${Money.format(vat, withSymbol: true)})' : ''}',
                                ),
                                trailing: Text(
                                  Money.format(
                                    e.lineTotalFor(isWeighted: item.isWeighted),
                                    withSymbol: true,
                                  ),
                                  style: theme.textTheme.titleSmall,
                                ),
                              );
                            },
                          ),
                        ),
                        Material(
                          color: theme.colorScheme.surfaceContainerHigh,
                          child: SafeArea(
                            top: false,
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (r.isInvoice) ...[
                                    _totalRow(
                                      theme,
                                      'KDV hariç toplam',
                                      Money.format(netTotalKurus, withSymbol: true),
                                    ),
                                    const SizedBox(height: 2),
                                    _totalRow(
                                      theme,
                                      vatRatesSorted.isEmpty
                                          ? 'Ödenen KDV'
                                          : 'Ödenen KDV (${vatRatesSorted.map((e) => '%${e.key}: ${Money.format(e.value, withSymbol: true)}').join(', ')})',
                                      Money.format(totalVatKurus, withSymbol: true),
                                    ),
                                    const SizedBox(height: 4),
                                  ],
                                  _totalRow(
                                    theme,
                                    r.isInvoice ? 'Satırlar toplamı (KDV dahil)' : 'Satırlar toplamı',
                                    Money.format(summary.computedTotalKurus, withSymbol: true),
                                  ),
                                  const SizedBox(height: 4),
                                  _totalRow(
                                    theme,
                                    r.isInvoice ? 'Fatura dip toplamı' : 'Fiş dip toplamı',
                                    Money.format(r.totalAmountKurus, withSymbol: true),
                                    bold: true,
                                  ),
                                  if (diff != 0) ...[
                                    const SizedBox(height: 4),
                                    _totalRow(
                                      theme,
                                      'Fark',
                                      '${diff > 0 ? '+' : ''}${Money.format(diff, withSymbol: true)}',
                                      color: theme.colorScheme.error,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _totalRow(ThemeData theme, String label, String value,
      {bool bold = false, Color? color}) {
    final style = (bold ? theme.textTheme.titleMedium : theme.textTheme.bodyMedium)
        ?.copyWith(color: color);
    return Row(
      children: [
        Expanded(child: Text(label, style: style)),
        Text(value, style: style),
      ],
    );
  }
}
