import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/scale_barcode.dart';
import '../../data/product_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';

/// Tek bir ürün için manuel sayım / fire / stok düzeltme penceresi.
/// Sebep alanı tamamen opsiyoneldir; her değişiklik geçmişe yazılır.
Future<bool?> showStockAdjustDialog(BuildContext context, Product product) async {
  final stockCtrl = TextEditingController(
    text: ScaleBarcode.formatQuantity(
      product.currentStock,
      isWeighted: product.isWeighted,
      withUnit: false,
    ),
  );
  final reasonCtrl = TextEditingController();

  final result = await showDialog<({int newStock, String reason})>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final parsed = product.isWeighted
            ? ScaleBarcode.parseKgToGrams(stockCtrl.text)
            : int.tryParse(stockCtrl.text.trim());
        final delta = parsed == null ? null : parsed - product.currentStock;
        final theme = Theme.of(ctx);

        return AlertDialog(
          title: const Text('Stok Düzelt / Sayım'),
          content: SingleChildScrollView(
            child: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(product.name, style: theme.textTheme.titleSmall),
                  Text(
                    'Mevcut stok: ${ScaleBarcode.formatQuantity(product.currentStock, isWeighted: product.isWeighted)}',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: stockCtrl,
                    autofocus: true,
                    keyboardType: product.isWeighted
                        ? const TextInputType.numberWithOptions(decimal: true)
                        : TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                        product.isWeighted ? RegExp(r'[0-9.,]') : RegExp(r'-?[0-9]'),
                      ),
                    ],
                    onChanged: (_) => setDialogState(() {}),
                    onTap: () => stockCtrl.selection =
                        TextSelection(baseOffset: 0, extentOffset: stockCtrl.text.length),
                    decoration: InputDecoration(
                      labelText: product.isWeighted ? 'Yeni stok (kg)' : 'Yeni stok (adet)',
                      suffixText: product.isWeighted ? 'kg' : 'ad.',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  if (delta != null && delta != 0) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Fark: ${delta > 0 ? '+' : ''}${ScaleBarcode.formatQuantity(delta, isWeighted: product.isWeighted)}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: delta > 0 ? Colors.green : theme.colorScheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: reasonCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Sebep (opsiyonel)',
                      hintText: 'Örn: Sayım, Fire, Kırık...',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tag in const ['Sayım', 'Fire', 'Kırık / Zayi'])
                        ActionChip(
                          label: Text(tag),
                          onPressed: () {
                            reasonCtrl.text = tag;
                            setDialogState(() {});
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç')),
            FilledButton(
              onPressed: parsed == null || delta == 0
                  ? null
                  : () => Navigator.pop(ctx, (newStock: parsed, reason: reasonCtrl.text.trim())),
              child: const Text('Stoku Güncelle'),
            ),
          ],
        );
      },
    ),
  );

  stockCtrl.dispose();
  reasonCtrl.dispose();
  if (result == null || !context.mounted) return false;

  final repo = context.read<ProductRepository>();
  SupabaseSyncService? sync;
  try {
    sync = context.read<SupabaseSyncService>();
  } catch (_) {}
  await repo.adjustStock(
    barcode: product.barcode,
    newStock: result.newStock,
    reason: result.reason,
  );
  sync?.tryAutoSync();
  return true;
}

/// Tüm stok düzeltme / sayım geçmişini gösteren ekran.
class StockAdjustmentsScreen extends StatefulWidget {
  const StockAdjustmentsScreen({super.key});

  @override
  State<StockAdjustmentsScreen> createState() => _StockAdjustmentsScreenState();
}

class _StockAdjustmentsScreenState extends State<StockAdjustmentsScreen> {
  List<StockAdjustmentRecord> _records = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = context.read<ProductRepository>();
    setState(() => _loading = true);
    final list = await repo.listStockAdjustments();
    if (!mounted) return;
    setState(() {
      _records = list;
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

  String _reasonLabel(String raw) {
    if (raw.isEmpty) return 'Stok düzeltme';
    if (raw == 'opening') return 'Açılış / eşitleme';
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Stok Düzeltme Geçmişi')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _refreshWithSync,
                  child: _records.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: const [
                            SizedBox(
                              height: 260,
                              child: Center(
                                child: Text('Henüz stok düzeltme kaydı yok.'),
                              ),
                            ),
                          ],
                        )
                      : ListView.separated(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.all(12),
                          itemCount: _records.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, i) {
                            final r = _records[i];
                            final pos = r.delta > 0;
                            return Card(
                              child: ListTile(
                                title: Text(r.productName),
                                subtitle: Text(
                                  '${DateFormat('dd.MM.yyyy HH:mm').format(r.createdAt)}  •  ${_reasonLabel(r.reason)}',
                                ),
                                trailing: Text(
                                  '${pos ? '+' : ''}${ScaleBarcode.formatQuantity(r.delta, isWeighted: r.isWeighted)}',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: pos ? Colors.green : theme.colorScheme.error,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
        ),
      ),
    );
  }
}
