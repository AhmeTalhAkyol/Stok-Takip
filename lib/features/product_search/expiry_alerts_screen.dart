import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/scale_barcode.dart';
import '../../core/trusted_clock.dart';
import '../../data/receipt_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';

enum _ExpiryFilter { expired, days30, days60, all }

class ExpiryAlertsScreen extends StatefulWidget {
  const ExpiryAlertsScreen({super.key});

  @override
  State<ExpiryAlertsScreen> createState() => _ExpiryAlertsScreenState();
}

class _ExpiryAlertsScreenState extends State<ExpiryAlertsScreen> {
  _ExpiryFilter _filter = _ExpiryFilter.days60;
  List<ExpiringBatchRecord> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  int? get _maxDays => switch (_filter) {
        _ExpiryFilter.expired => -1,
        _ExpiryFilter.days30 => 30,
        _ExpiryFilter.days60 => 60,
        _ExpiryFilter.all => null,
      };

  Future<void> _load() async {
    final repo = context.read<ReceiptRepository>();
    setState(() => _loading = true);
    final list = await repo.listExpiringBatches(maxDaysFromNow: _maxDays);
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
  }

  Future<void> _refreshWithSync() async {
    SupabaseSyncService? sync;
    try {
      sync = context.read<SupabaseSyncService>();
    } catch (_) {}
    if (sync != null) await sync.trySyncOnRefresh();
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = TrustedClock.now();
    final today = DateTime(now.year, now.month, now.day);

    return Scaffold(
      appBar: AppBar(title: const Text('SKT Yaklaşan Ürünler')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: SegmentedButton<_ExpiryFilter>(
                  segments: const [
                    ButtonSegment(value: _ExpiryFilter.expired, label: Text('Geçmiş')),
                    ButtonSegment(value: _ExpiryFilter.days30, label: Text('30 Gün')),
                    ButtonSegment(value: _ExpiryFilter.days60, label: Text('60 Gün')),
                    ButtonSegment(value: _ExpiryFilter.all, label: Text('Tümü')),
                  ],
                  selected: {_filter},
                  onSelectionChanged: (s) {
                    setState(() => _filter = s.first);
                    _load();
                  },
                ),
              ),
              if (_loading) const LinearProgressIndicator(),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _refreshWithSync,
                  child: _items.isEmpty && !_loading
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: const [
                            SizedBox(
                              height: 260,
                              child: Center(
                                child: Text(
                                  'Bu aralıkta SKT kaydı bulunmuyor.\n'
                                  'Mal kabul yaparken ürünlere opsiyonel SKT ekleyebilirsiniz.',
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ),
                          ],
                        )
                      : ListView.separated(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                          itemCount: _items.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, i) {
                            final item = _items[i];
                            final expOnly = DateTime(
                              item.expiryDate.year,
                              item.expiryDate.month,
                              item.expiryDate.day,
                            );
                            final daysLeft = expOnly.difference(today).inDays;
                            final isExpired = daysLeft < 0;
                            final isSoon = daysLeft >= 0 && daysLeft <= 30;
                            final badgeColor = isExpired
                                ? theme.colorScheme.error
                                : (isSoon ? Colors.orange.shade800 : Colors.green);
                            final badgeText = isExpired
                                ? '${daysLeft.abs()} gün geçti!'
                                : (daysLeft == 0 ? 'Bugün son gün!' : '$daysLeft gün kaldı');

                            return Card(
                              child: ListTile(
                                title: Text(item.productName),
                                subtitle: Text(
                                  'SKT: ${DateFormat('dd.MM.yyyy').format(item.expiryDate)}  •  '
                                  '${item.supplierName}  •  Stok: '
                                  '${ScaleBarcode.formatQuantity(item.currentStock, isWeighted: item.isWeighted)}',
                                ),
                                trailing: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: badgeColor.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    badgeText,
                                    style: theme.textTheme.labelMedium?.copyWith(
                                      color: badgeColor,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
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
