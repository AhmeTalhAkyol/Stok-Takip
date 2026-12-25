import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../data/product_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';

/// Marka / arama filtresine göre toplu % zam veya indirim uygulama ekranı.
class BulkPriceUpdateScreen extends StatefulWidget {
  const BulkPriceUpdateScreen({super.key});

  @override
  State<BulkPriceUpdateScreen> createState() => _BulkPriceUpdateScreenState();
}

class _BulkPriceUpdateScreenState extends State<BulkPriceUpdateScreen> {
  final _filterCtrl = TextEditingController();
  final _percentCtrl = TextEditingController(text: '10');
  Timer? _debounce;
  List<Product> _matched = const [];
  bool _loading = true;
  bool _saving = false;
  int? _roundToKurus = 100; // Varsayılan: 1 ₺'ye yuvarla

  double? get _percent {
    final cleaned = _percentCtrl.text.trim().replaceAll(',', '.');
    return double.tryParse(cleaned);
  }

  List<Product> get _eligible =>
      _matched.where((p) => p.sellingPriceKurus > 0).toList();

  @override
  void initState() {
    super.initState();
    _loadMatches();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _filterCtrl.dispose();
    _percentCtrl.dispose();
    super.dispose();
  }

  void _onFilterChanged(String _) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _loadMatches);
  }

  Future<void> _loadMatches() async {
    final repo = context.read<ProductRepository>();
    setState(() => _loading = true);
    final res = await repo.listAll(query: _filterCtrl.text.trim());
    if (!mounted) return;
    setState(() {
      _matched = [for (final r in res) r.product];
      _loading = false;
    });
  }

  Future<void> _apply() async {
    final pct = _percent;
    if (pct == null || pct == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Geçerli bir yüzde girin (ör. 10 veya -10).')),
      );
      return;
    }
    final eligible = _eligible;
    if (eligible.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Güncellenecek fiyatlı ürün bulunamadı.')),
      );
      return;
    }

    final sign = pct > 0 ? '+' : '';
    final filterText = _filterCtrl.text.trim();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Toplu Fiyat Güncelleme'),
        content: Text(
          '${filterText.isEmpty ? 'Tüm aktif ürünler' : '"$filterText" filtresindeki ürünler'} '
          'için ${eligible.length} ürünün satış fiyatına $sign%${pct.toStringAsFixed(pct.truncateToDouble() == pct ? 0 : 1)} '
          'uygulanacak.\n\nDevam etmek istiyor musunuz?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Uygula'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final repo = context.read<ProductRepository>();
    final sync = context.read<SupabaseSyncService>();
    final messenger = ScaffoldMessenger.of(context);

    setState(() => _saving = true);
    try {
      final count = await repo.bulkUpdateSellingPrice(
        query: filterText,
        percentChange: pct,
        roundToKurus: _roundToKurus,
      );
      sync.tryAutoSync();
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('$count ürünün satış fiyatı güncellendi.')),
      );
      await _loadMatches();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pct = _percent ?? 0;
    final eligible = _eligible;
    final preview = eligible.take(12).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Toplu Fiyat Güncelleme')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _filterCtrl,
                      onChanged: _onFilterChanged,
                      decoration: InputDecoration(
                        labelText: 'Ürün adı veya marka filtresi (boş = tüm aktif ürünler)',
                        hintText: 'Örn: DESTEK, H.P, KREM...',
                        prefixIcon: const Icon(Icons.filter_list),
                        border: const OutlineInputBorder(),
                        suffixIcon: _filterCtrl.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.clear),
                                onPressed: () {
                                  _filterCtrl.clear();
                                  _loadMatches();
                                },
                              ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _percentCtrl,
                      onChanged: (_) => setState(() {}),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                        signed: true,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[-0-9.,]')),
                      ],
                      decoration: const InputDecoration(
                        labelText: 'Yüzde değişim (zam için +, indirim için -)',
                        suffixText: '%',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final p in [5, 10, 15, 20, 25, -5, -10])
                          ActionChip(
                            label: Text('${p > 0 ? '+' : ''}%$p'),
                            onPressed: () {
                              _percentCtrl.text = '$p';
                              setState(() {});
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text('Yuvarlama:', style: theme.textTheme.labelLarge),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final opt in [
                                  (label: 'Yok', val: null),
                                  (label: '1 ₺', val: 100),
                                  (label: '5 ₺', val: 500),
                                  (label: '10 ₺', val: 1000),
                                ])
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      label: Text(opt.label),
                                      selected: _roundToKurus == opt.val,
                                      onSelected: (_) =>
                                          setState(() => _roundToKurus = opt.val),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Row(
                  children: [
                    Text(
                      _loading
                          ? 'Ürünler yükleniyor...'
                          : 'Etkilenecek ürün: ${eligible.length} / ${_matched.length}',
                      style: theme.textTheme.titleSmall,
                    ),
                    const Spacer(),
                    if (eligible.length > preview.length)
                      Text(
                        'İlk ${preview.length} önizleme',
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : eligible.isEmpty
                        ? const Center(
                            child: Text('Fiyatı tanımlı eşleşen ürün yok.'),
                          )
                        : ListView.separated(
                            itemCount: preview.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final p = preview[i];
                              final oldGross = p.sellingPriceWithVatKurus;
                              final calc = ProductRepository.computeBulkSellingPrice(
                                p,
                                percentChange: pct,
                                roundToKurus: _roundToKurus,
                              );
                              final unit = p.isWeighted ? '/kg' : '';
                              return ListTile(
                                dense: true,
                                title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                subtitle: Text(p.barcode),
                                trailing: Text(
                                  '${Money.format(oldGross, withSymbol: true)}$unit → '
                                  '${Money.format(calc.newGrossKurus, withSymbol: true)}$unit',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: calc.newGrossKurus > oldGross
                                        ? theme.colorScheme.primary
                                        : calc.newGrossKurus < oldGross
                                            ? theme.colorScheme.error
                                            : null,
                                  ),
                                ),
                              );
                            },
                          ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _saving || _loading || eligible.isEmpty || pct == 0
                          ? null
                          : _apply,
                      icon: const Icon(Icons.price_change_outlined),
                      label: Text(
                        _saving
                            ? 'Güncelleniyor...'
                            : '${eligible.length} Ürüne Uygula',
                      ),
                    ),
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
