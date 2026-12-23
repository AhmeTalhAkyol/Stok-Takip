import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/money.dart';
import '../../domain/models.dart';
import 'receipt_draft.dart';

enum PriceMode { unit, lineTotal }

enum VatInputMode { included, excluded }

enum MergeMode { addOnTop, replace }

/// Panelin sonucu. [newProduct] doluysa önce ürün oluşturulmalı.
class LineEntryResult {
  const LineEntryResult({
    required this.barcode,
    required this.productName,
    required this.quantity,
    required this.unitPriceKurus,
    required this.vatRate,
    required this.mergeMode,
    this.newProduct,
  });

  final String barcode;
  final String productName;
  final int quantity;
  final int unitPriceKurus; // KDV DAHİL birim alış fiyatı (kuruş)
  final int vatRate;
  final MergeMode mergeMode;
  final Product? newProduct;
}

/// Barkod okutulunca açılan giriş paneli.
Future<LineEntryResult?> showLineEntrySheet(
  BuildContext context, {
  required String barcode,
  Product? product,
  LastPurchase? lastPurchase,
  DraftLine? existingLine,
}) {
  return showModalBottomSheet<LineEntryResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => LineEntrySheet(
      barcode: barcode,
      product: product,
      lastPurchase: lastPurchase,
      existingLine: existingLine,
    ),
  );
}

class LineEntrySheet extends StatefulWidget {
  const LineEntrySheet({
    super.key,
    required this.barcode,
    this.product,
    this.lastPurchase,
    this.existingLine,
  });

  final String barcode;
  final Product? product;
  final LastPurchase? lastPurchase;
  final DraftLine? existingLine;

  @override
  State<LineEntrySheet> createState() => _LineEntrySheetState();
}

class _LineEntrySheetState extends State<LineEntrySheet> {
  final _formKey = GlobalKey<FormState>();
  final _qty = TextEditingController();
  final _price = TextEditingController();
  final _name = TextEditingController();
  final _sellPrice = TextEditingController();
  final _packSize = TextEditingController();
  final _qtyFocus = FocusNode();
  final _priceFocus = FocusNode();

  PriceMode _priceMode = PriceMode.unit;
  VatInputMode _vatMode = VatInputMode.included;
  late int _vatRate;
  MergeMode _mergeMode = MergeMode.addOnTop;

  bool get _isNew => widget.product == null;

  @override
  void initState() {
    super.initState();
    _vatRate = widget.product?.vatRate ?? 1;
    // Fiyatı taslaktaki satırdan veya son alıştan önceden doldur (KDV dahil kayıtlıdır).
    final unit = widget.existingLine?.unitPriceKurus ?? widget.lastPurchase?.unitPriceKurus;
    if (unit != null) _price.text = Money.format(unit);
    _qty.addListener(_refresh);
    _price.addListener(_refresh);
    _packSize.addListener(_refresh);
  }

  void _refresh() => setState(() {});

  @override
  void dispose() {
    for (final c in [_qty, _price, _name, _sellPrice, _packSize]) {
      c.dispose();
    }
    _qtyFocus.dispose();
    _priceFocus.dispose();
    super.dispose();
  }

  int? get _quantity => int.tryParse(_qty.text.trim());
  int? get _enteredPrice => Money.parseToKurus(_price.text);

  /// Girilen değere göre KDV DAHİL birim fiyat (kuruş).
  int? get _unitKurus {
    final raw = _enteredPrice;
    final q = _quantity;
    if (raw == null) return null;
    final gross = _vatMode == VatInputMode.excluded ? Money.addVat(raw, _vatRate) : raw;
    if (_priceMode == PriceMode.unit) return gross;
    if (q == null || q <= 0) return null;
    return Money.unitFromTotal(gross, q);
  }

  int? get _grossEnteredKurus {
    final raw = _enteredPrice;
    if (raw == null) return null;
    return _vatMode == VatInputMode.excluded ? Money.addVat(raw, _vatRate) : raw;
  }

  int? get _lineTotalKurus {
    final u = _unitKurus;
    final q = _quantity;
    if (u == null || q == null) return null;
    return Money.lineTotal(q, u);
  }

  int? get _packSizeValue => _isNew
      ? int.tryParse(_packSize.text.trim())
      : widget.product?.packSize;

  void _bumpQty(int n) {
    final next = (_quantity ?? 0) + n;
    _qty.text = '$next';
    _qty.selection = TextSelection.collapsed(offset: _qty.text.length);
    _qtyFocus.requestFocus();
  }

  void _switchPriceMode(PriceMode mode) {
    if (mode == _priceMode) return;
    // Mod değişince karşı değeri alana taşı; böylece bilgi kaybolmaz.
    final unit = _unitKurus;
    final total = _lineTotalKurus;
    setState(() {
      _priceMode = mode;
      if (mode == PriceMode.lineTotal && total != null) {
        _price.text = Money.format(total);
      } else if (mode == PriceMode.unit && unit != null) {
        _price.text = Money.format(unit);
      }
    });
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final q = _quantity!;
    final unit = _unitKurus!;
    final name = _isNew ? _name.text.trim() : widget.product!.name;
    Navigator.pop(
      context,
      LineEntryResult(
        barcode: widget.barcode,
        productName: name,
        quantity: q,
        unitPriceKurus: unit,
        vatRate: _vatRate,
        mergeMode: widget.existingLine == null ? MergeMode.replace : _mergeMode,
        newProduct: _isNew
            ? Product(
                barcode: widget.barcode,
                name: name,
                sellingPriceKurus: Money.parseToKurus(_sellPrice.text) ?? 0,
                packSize: _packSizeValue,
                vatRate: _vatRate,
              )
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final existing = widget.existingLine;
    final pack = _packSizeValue;
    final quickSteps = <int>{6, 12, 24, if (pack != null && pack > 1) pack}.toList()..sort();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(theme),
                  const SizedBox(height: 12),
                  if (_isNew) ..._buildNewProductFields(),
                  if (existing != null) ...[
                    Text(
                      'Taslakta zaten var: ${existing.quantity} adet × ${Money.format(existing.unitPriceKurus)}',
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.tertiary),
                    ),
                    const SizedBox(height: 6),
                    SegmentedButton<MergeMode>(
                      segments: const [
                        ButtonSegment(value: MergeMode.addOnTop, label: Text('Üstüne ekle'), icon: Icon(Icons.add)),
                        ButtonSegment(value: MergeMode.replace, label: Text('Adedi güncelle'), icon: Icon(Icons.edit)),
                      ],
                      selected: {_mergeMode},
                      onSelectionChanged: (s) => setState(() => _mergeMode = s.first),
                    ),
                    const SizedBox(height: 12),
                  ],
                  // ADET
                  TextFormField(
                    controller: _qty,
                    focusNode: _qtyFocus,
                    autofocus: !_isNew, // yeni üründe önce ad girilir
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    textInputAction: TextInputAction.next,
                    onFieldSubmitted: (_) => _priceFocus.requestFocus(),
                    style: theme.textTheme.headlineSmall,
                    decoration: InputDecoration(
                      labelText: existing != null && _mergeMode == MergeMode.addOnTop
                          ? 'Eklenecek adet'
                          : 'Adet',
                      border: const OutlineInputBorder(),
                      helperText: existing != null && _mergeMode == MergeMode.addOnTop && _quantity != null
                          ? 'Yeni toplam: ${existing.quantity + _quantity!} adet'
                          : null,
                    ),
                    validator: (v) {
                      final q = int.tryParse(v?.trim() ?? '');
                      if (q == null || q <= 0) return 'Geçerli bir adet girin';
                      return null;
                    },
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final s in quickSteps)
                        ActionChip(
                          label: Text(s == pack && !{6, 12, 24}.contains(s) ? '+$s (koli)' : '+$s'),
                          onPressed: () => _bumpQty(s),
                        ),
                      if (_qty.text.isNotEmpty)
                        ActionChip(
                          avatar: const Icon(Icons.backspace_outlined, size: 18),
                          label: const Text('Sıfırla'),
                          onPressed: () {
                            _qty.clear();
                            _qtyFocus.requestFocus();
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  // FİYAT & KDV
                  SegmentedButton<PriceMode>(
                    segments: const [
                      ButtonSegment(value: PriceMode.unit, label: Text('Birim fiyat')),
                      ButtonSegment(value: PriceMode.lineTotal, label: Text('Satır toplamı')),
                    ],
                    selected: {_priceMode},
                    onSelectionChanged: (s) => _switchPriceMode(s.first),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: SegmentedButton<VatInputMode>(
                          segments: const [
                            ButtonSegment(value: VatInputMode.included, label: Text('KDV dahil')),
                            ButtonSegment(value: VatInputMode.excluded, label: Text('KDV hariç')),
                          ],
                          selected: {_vatMode},
                          onSelectionChanged: (s) => setState(() => _vatMode = s.first),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final rate in Product.supportedVatRates)
                        ChoiceChip(
                          label: Text(
                            rate == 1
                                ? '%1 (Gıda)'
                                : rate == 20
                                    ? '%20 (Kozmetik/Genel)'
                                    : '%$rate',
                          ),
                          selected: _vatRate == rate,
                          onSelected: (_) => setState(() => _vatRate = rate),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _price,
                    focusNode: _priceFocus,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _submit(),
                    onTap: () => _price.selection =
                        TextSelection(baseOffset: 0, extentOffset: _price.text.length),
                    decoration: InputDecoration(
                      labelText: _priceMode == PriceMode.unit ? 'Birim alış fiyatı (₺)' : 'Satır toplamı (₺)',
                      border: const OutlineInputBorder(),
                      suffixText: '₺',
                    ),
                    validator: (v) {
                      if (Money.parseToKurus(v ?? '') == null) return 'Geçerli bir tutar girin';
                      if (_priceMode == PriceMode.lineTotal && (_quantity ?? 0) <= 0) {
                        return 'Önce adet girin';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 6),
                  _buildComputedInfo(theme),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Vazgeç'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: FilledButton.icon(
                          onPressed: _submit,
                          icon: const Icon(Icons.check),
                          label: Text(_isNew ? 'Ürünü oluştur ve ekle' : 'Taslağa ekle'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(ThemeData theme) {
    final p = widget.product;
    final last = widget.lastPurchase;
    if (p == null) {
      return Row(
        children: [
          Icon(Icons.fiber_new, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Kayıtlı olmayan ürün', style: theme.textTheme.titleLarge),
                Text(widget.barcode, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(p.name, style: theme.textTheme.titleLarge),
        Text(widget.barcode, style: theme.textTheme.bodySmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            Text('Stok: ${p.currentStock}'),
            Text('Son alış: ${last == null ? '-' : '${Money.format(last.unitPriceKurus, withSymbol: true)} '
                '(${last.quantity} ad., ${DateFormat('dd.MM.yyyy').format(last.date)})'}'),
            if (p.packSize != null) Text('Koli: ${p.packSize}'),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildNewProductFields() => [
        TextFormField(
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.next,
          onFieldSubmitted: (_) => _qtyFocus.requestFocus(),
          decoration: const InputDecoration(labelText: 'Ürün adı *', border: OutlineInputBorder()),
          validator: (v) => (v == null || v.trim().isEmpty) ? 'Ürün adı zorunlu' : null,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextFormField(
                controller: _sellPrice,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                decoration: const InputDecoration(
                  labelText: 'Satış fiyatı',
                  suffixText: '₺',
                  border: OutlineInputBorder(),
                ),
                validator: (v) => (v != null && v.trim().isNotEmpty && Money.parseToKurus(v) == null)
                    ? 'Geçersiz tutar'
                    : null,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextFormField(
                controller: _packSize,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'Koli içi (ops.)',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
          ],
        ),
        const Divider(height: 24),
      ];

  Widget _buildComputedInfo(ThemeData theme) {
    final unit = _unitKurus;
    final total = _lineTotalKurus;
    if (unit == null || total == null) {
      return Text(' ', style: theme.textTheme.bodyMedium);
    }
    final grossEntered = _grossEnteredKurus ?? total;
    final text = _vatMode == VatInputMode.excluded
        ? 'KDV dahil (+%$_vatRate): birim ${Money.format(unit, withSymbol: true)} • '
            'toplam ${Money.format(total, withSymbol: true)}'
        : _priceMode == PriceMode.unit
            ? 'Satır toplamı: ${Money.format(total, withSymbol: true)}'
            : 'Birim fiyat: ${Money.format(unit, withSymbol: true)}';
    final diff = _priceMode == PriceMode.lineTotal ? total - grossEntered : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: theme.textTheme.titleMedium),
        if (diff != 0)
          Text(
            'Yuvarlama farkı: ${Money.format(diff)} ₺ (adet × birim = ${Money.format(total)})',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
          ),
      ],
    );
  }
}
