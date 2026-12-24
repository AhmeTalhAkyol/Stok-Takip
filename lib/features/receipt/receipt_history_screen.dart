import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../data/receipt_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';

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
  List<ReceiptSummary> _items = [];
  bool _loading = true;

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
    final repo = context.read<ReceiptRepository>();
    setState(() => _loading = true);
    final items = await repo.listReceipts(query: _search.text);
    if (!mounted) return;
    setState(() {
      _items = items;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Fiş Geçmişi')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: TextField(
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  onChanged: _onSearchChanged,
                  onSubmitted: (_) => _load(),
                  decoration: InputDecoration(
                    hintText: 'Tedarikçi veya fiş no ara',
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
              if (_loading) const LinearProgressIndicator(),
              Expanded(child: _buildBody()),
            ],
          ),
        ),
      ),
    );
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

  Widget _buildBody() {
    if (!_loading && _items.isEmpty) {
      final hasQuery = _search.text.trim().isNotEmpty;
      final emptyMsg = hasQuery
          ? '"${_search.text.trim()}" için fiş bulunamadı.'
          : 'Henüz kaydedilmiş mal kabul fişi yok.';
      return RefreshIndicator(
        onRefresh: _refreshWithSync,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: 300,
              child: Center(child: Text(emptyMsg, textAlign: TextAlign.center)),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refreshWithSync,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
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
                    Text(r.supplierName, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 2),
                    Text(
                      '${DateFormat('dd.MM.yyyy').format(r.receiptDate)}'
                      '${r.receiptNo == null ? '' : '  •  No: ${r.receiptNo}'}',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${summary.lineCount} kalem  •  ${summary.totalQuantity} adet',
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
      appBar: AppBar(title: Text(r.supplierName)),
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
                              'Tarih: ${DateFormat('dd.MM.yyyy').format(r.receiptDate)}'
                              '${r.receiptNo == null ? '' : '  •  Fiş No: ${r.receiptNo}'}',
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${summary.lineCount} kalem  •  ${summary.totalQuantity} adet',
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
                      return const Center(child: Text('Bu fişte satır bulunamadı.'));
                    }
                    var totalVatKurus = 0;
                    final vatByRate = <int, int>{};
                    for (final item in entries) {
                      final vat = item.entry.vatFor(isWeighted: item.isWeighted);
                      totalVatKurus += vat;
                      if (vat > 0) {
                        vatByRate[item.entry.vatRate] =
                            (vatByRate[item.entry.vatRate] ?? 0) + vat;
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
                              final vat = e.vatFor(isWeighted: item.isWeighted);
                              return ListTile(
                                title: Text(item.productName),
                                subtitle: Text(
                                  '${e.barcode}  •  '
                                  '${ScaleBarcode.formatQuantity(e.quantity, isWeighted: item.isWeighted)} × '
                                  '${Money.format(e.unitPurchasePriceKurus, withSymbol: true)}'
                                  '${item.isWeighted ? '/kg' : ''}'
                                  '${e.vatRate > 0 ? '  •  KDV %${e.vatRate} (${Money.format(vat, withSymbol: true)})' : ''}',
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
                                  _totalRow(
                                    theme,
                                    'Satırlar toplamı (KDV dahil)',
                                    Money.format(summary.computedTotalKurus, withSymbol: true),
                                  ),
                                  const SizedBox(height: 4),
                                  _totalRow(
                                    theme,
                                    'Fiş dip toplamı',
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
