import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../data/product_repository.dart';
import '../../domain/models.dart';

class ProductSearchScreen extends StatefulWidget {
  const ProductSearchScreen({super.key});

  @override
  State<ProductSearchScreen> createState() => _ProductSearchScreenState();
}

class _ProductSearchScreenState extends State<ProductSearchScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  List<ProductSearchResult> _results = [];
  String _query = '';
  bool _loading = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _search(value));
  }

  /// Bluetooth barkod okuyucu (HID) barkodu yazıp Enter gönderir:
  /// anında arama yapılır ve alan yeni okuma için seçili kalır.
  void _onSubmitted(String value) {
    _debounce?.cancel();
    _search(value);
    _focus.requestFocus();
    _controller.selection = TextSelection(baseOffset: 0, extentOffset: _controller.text.length);
  }

  Future<void> _search(String value) async {
    final repo = context.read<ProductRepository>();
    setState(() => _loading = true);
    final res = await repo.search(value);
    if (!mounted) return;
    setState(() {
      _query = value.trim();
      _results = res;
      _loading = false;
    });
  }

  Future<void> _addSample() async {
    final repo = context.read<ProductRepository>();
    const samples = [
      Product(barcode: '8690000000012', name: 'Süt 1L', sellingPriceKurus: 3250, currentStock: 0),
      Product(barcode: '0012345', name: 'Şeker 1 kg', sellingPriceKurus: 4590, currentStock: 0),
    ];
    for (final s in samples) {
      if (await repo.getByBarcode(s.barcode) == null) await repo.insert(s);
    }
    if (mounted && _query.isNotEmpty) _search(_query);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ürün Arama')),
      floatingActionButton: kDebugMode
          ? FloatingActionButton.small(
              tooltip: 'Örnek ürün ekle (debug)',
              onPressed: _addSample,
              child: const Icon(Icons.add),
            )
          : null,
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: TextField(
                  controller: _controller,
                  focusNode: _focus,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onChanged: _onChanged,
                  onSubmitted: _onSubmitted,
                  decoration: InputDecoration(
                    hintText: 'Ürün adı veya barkod',
                    prefixIcon: const Icon(Icons.qr_code_scanner),
                    border: const OutlineInputBorder(),
                    suffixIcon: _controller.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _controller.clear();
                              _search('');
                              _focus.requestFocus();
                            },
                          ),
                  ),
                ),
              ),
              if (_loading) const LinearProgressIndicator(),
              Expanded(child: _buildResults()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResults() {
    if (_query.isEmpty) {
      return const Center(child: Text('Aramak için ad yazın veya barkod okutun.'));
    }
    if (_results.isEmpty) {
      return Center(child: Text('"$_query" için ürün bulunamadı.'));
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 80),
      itemCount: _results.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, i) => _ProductCard(result: _results[i]),
    );
  }
}

class _ProductCard extends StatelessWidget {
  const _ProductCard({required this.result});
  final ProductSearchResult result;

  @override
  Widget build(BuildContext context) {
    final p = result.product;
    final last = result.lastPurchase;
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(p.name, style: theme.textTheme.titleMedium),
            Text(p.barcode, style: theme.textTheme.bodySmall),
            const SizedBox(height: 10),
            Row(
              children: [
                _Info(label: 'Satış fiyatı', value: Money.format(p.sellingPriceKurus, withSymbol: true)),
                _Info(label: 'Mevcut stok', value: '${p.currentStock}'),
              ],
            ),
            const Divider(height: 20),
            if (last == null)
              Text('Henüz alış kaydı yok', style: theme.textTheme.bodyMedium)
            else
              Row(
                children: [
                  _Info(label: 'Son alış tarihi', value: DateFormat('dd.MM.yyyy').format(last.date)),
                  _Info(label: 'Son alış adedi', value: '${last.quantity}'),
                  _Info(label: 'Birim alış', value: Money.format(last.unitPriceKurus, withSymbol: true)),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _Info extends StatelessWidget {
  const _Info({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.labelSmall),
          Text(value, style: theme.textTheme.titleSmall),
        ],
      ),
    );
  }
}
