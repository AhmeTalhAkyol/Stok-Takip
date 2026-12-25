import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../core/trusted_clock.dart';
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
    this.isWeighted = false,
    this.expiryDate,
    this.newProduct,
  });

  final String barcode;
  final String productName;
  final int quantity; // adetli: adet, kiloluk: gram
  final int unitPriceKurus; // KDV DAHİL birim veya kg alış fiyatı (kuruş)
  final int vatRate;
  final MergeMode mergeMode;
  final bool isWeighted;
  final DateTime? expiryDate;
  final Product? newProduct;
}

/// Barkod okutulunca açılan giriş paneli.
Future<LineEntryResult?> showLineEntrySheet(
  BuildContext context, {
  required String barcode,
  Product? product,
  LastPurchase? lastPurchase,
  DraftLine? existingLine,
  int? initialWeightGrams,
  bool includeVat = true,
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
      initialWeightGrams: initialWeightGrams,
      includeVat: includeVat,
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
    this.initialWeightGrams,
    this.includeVat = true,
  });

  final String barcode;
  final Product? product;
  final LastPurchase? lastPurchase;
  final DraftLine? existingLine;
  final int? initialWeightGrams;

  /// `false` ise (Fiş - KDV'siz) KDV seçimi gizlenir ve KDV %0 uygulanır.
  final bool includeVat;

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
  VatInputMode _vatMode = VatInputMode.excluded;
  late int _vatRate;
  int _newProductVatRate = 1;
  bool _sellPriceIncludesVat = true;
  late bool _isWeighted;
  MergeMode _mergeMode = MergeMode.addOnTop;
  DateTime? _expiryDate;

  bool get _isNew => widget.product == null;
  int get _effectiveProductVatRate => widget.includeVat ? _vatRate : _newProductVatRate;

  @override
  void initState() {
    super.initState();
    _vatRate = widget.includeVat
        ? (widget.existingLine?.vatRate ?? widget.product?.vatRate ?? 1)
        : 0;
    if (!widget.includeVat) {
      _vatMode = VatInputMode.included;
    }
    _isWeighted = widget.product?.isWeighted ?? (widget.initialWeightGrams != null);
    _expiryDate = widget.existingLine?.expiryDate;
    // Terazi barkodu okutulduysa etiketteki gramajı kg olarak otomatik doldur.
    if (widget.initialWeightGrams != null && widget.initialWeightGrams! > 0) {
      _qty.text = ScaleBarcode.formatQuantity(
        widget.initialWeightGrams!,
        isWeighted: true,
        withUnit: false,
      );
    }
    // Fiyatı taslaktaki satırdan, son alıştan veya ürünün kayıtlı KDV hariç alış fiyatından doldur.
    final grossPrev = widget.existingLine?.unitPriceKurus ?? widget.lastPurchase?.unitPriceKurus;
    if (grossPrev != null) {
      _vatMode = VatInputMode.included;
      _price.text = Money.format(grossPrev);
    } else if (widget.product != null && widget.product!.purchasePriceKurus > 0) {
      _vatMode = VatInputMode.excluded;
      _price.text = Money.format(widget.product!.purchasePriceKurus);
    }
    _qty.addListener(_refresh);
    _price.addListener(_refresh);
    _sellPrice.addListener(_refresh);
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

  /// Adetli üründe adet, kiloluk üründe gram.
  int? get _quantity => _isWeighted
      ? ScaleBarcode.parseKgToGrams(_qty.text)
      : int.tryParse(_qty.text.trim());
  int? get _enteredPrice => Money.parseToKurus(_price.text);

  static int _pricePerKgFromTotal(int totalKurus, int grams) {
    if (grams <= 0) return 0;
    return (totalKurus * 1000 * 2 + grams) ~/ (grams * 2);
  }

  /// Girilen değere göre KDV DAHİL birim/kg fiyat (kuruş).
  int? get _unitKurus {
    final raw = _enteredPrice;
    final q = _quantity;
    if (raw == null) return null;
    final gross = _vatMode == VatInputMode.excluded ? Money.addVat(raw, _vatRate) : raw;
    if (_priceMode == PriceMode.unit) return gross;
    if (q == null || q <= 0) return null;
    return _isWeighted ? _pricePerKgFromTotal(gross, q) : Money.unitFromTotal(gross, q);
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
    return _isWeighted ? ScaleBarcode.lineTotalKurus(q, u) : Money.lineTotal(q, u);
  }

  int? get _packSizeValue => _isNew
      ? int.tryParse(_packSize.text.trim())
      : widget.product?.packSize;

  void _bumpQty(int delta) {
    final next = (_quantity ?? 0) + delta;
    _qty.text = _isWeighted
        ? ScaleBarcode.formatQuantity(next, isWeighted: true, withUnit: false)
        : '$next';
    _qty.selection = TextSelection.collapsed(offset: _qty.text.length);
    _qtyFocus.requestFocus();
  }

  void _switchPriceMode(PriceMode mode) {
    if (mode == _priceMode) return;
    // Mod değişince girilen tutarı aynı KDV modunda (hariçse hariç, dahilse dahil) karşı alana taşı.
    final raw = _enteredPrice;
    final q = _quantity;
    setState(() {
      _priceMode = mode;
      if (raw != null && q != null && q > 0) {
        if (mode == PriceMode.lineTotal) {
          final total = _isWeighted
              ? ScaleBarcode.lineTotalKurus(q, raw)
              : Money.lineTotal(q, raw);
          _price.text = Money.format(total);
        } else {
          final unit = _isWeighted
              ? _pricePerKgFromTotal(raw, q)
              : Money.unitFromTotal(raw, q);
          _price.text = Money.format(unit);
        }
      }
    });
  }

  Future<void> _pickExpiryDate() async {
    final now = TrustedClock.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _expiryDate ?? DateTime(now.year, now.month + 6, now.day),
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      helpText: 'Son Kullanma Tarihi (SKT)',
    );
    if (picked != null && mounted) {
      setState(() => _expiryDate = DateTime(picked.year, picked.month, picked.day));
    }
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final q = _quantity!;
    final unit = _unitKurus!;
    final name = _isNew ? _name.text.trim() : widget.product!.name;
    final productVatRate = _effectiveProductVatRate;
    final enteredSell = Money.parseToKurus(_sellPrice.text) ?? 0;
    final sellNetKurus = _sellPriceIncludesVat
        ? Money.netFromGross(enteredSell, productVatRate)
        : enteredSell;
    Navigator.pop(
      context,
      LineEntryResult(
        barcode: widget.barcode,
        productName: name,
        quantity: q,
        unitPriceKurus: unit,
        vatRate: widget.includeVat ? _vatRate : 0,
        mergeMode: widget.existingLine == null ? MergeMode.replace : _mergeMode,
        isWeighted: _isWeighted,
        expiryDate: _expiryDate,
        newProduct: _isNew
            ? Product(
                barcode: widget.barcode,
                name: name,
                sellingPriceKurus: sellNetKurus,
                purchasePriceKurus: Money.netFromGross(unit, productVatRate),
                packSize: _packSizeValue,
                vatRate: productVatRate,
                isWeighted: _isWeighted,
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
                      'Taslakta zaten var: '
                      '${ScaleBarcode.formatQuantity(existing.quantity, isWeighted: _isWeighted)} × '
                      '${Money.format(existing.unitPriceKurus)}${_isWeighted ? ' ₺/kg' : ''}',
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.tertiary),
                    ),
                    const SizedBox(height: 6),
                    SegmentedButton<MergeMode>(
                      segments: [
                        const ButtonSegment(
                          value: MergeMode.addOnTop,
                          label: Text('Üstüne ekle'),
                          icon: Icon(Icons.add),
                        ),
                        ButtonSegment(
                          value: MergeMode.replace,
                          label: Text(_isWeighted ? 'Ağırlığı güncelle' : 'Adedi güncelle'),
                          icon: const Icon(Icons.edit),
                        ),
                      ],
                      selected: {_mergeMode},
                      onSelectionChanged: (s) => setState(() => _mergeMode = s.first),
                    ),
                    const SizedBox(height: 12),
                  ],
                  // ADET veya AĞIRLIK (KG)
                  TextFormField(
                    controller: _qty,
                    focusNode: _qtyFocus,
                    autofocus: !_isNew && _qty.text.isEmpty,
                    keyboardType: _isWeighted
                        ? const TextInputType.numberWithOptions(decimal: true)
                        : TextInputType.number,
                    inputFormatters: [
                      _isWeighted
                          ? FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))
                          : FilteringTextInputFormatter.digitsOnly,
                    ],
                    textInputAction: TextInputAction.next,
                    onFieldSubmitted: (_) => _priceFocus.requestFocus(),
                    style: theme.textTheme.headlineSmall,
                    decoration: InputDecoration(
                      labelText: _isWeighted
                          ? (existing != null && _mergeMode == MergeMode.addOnTop
                              ? 'Eklenecek ağırlık (kg)'
                              : 'Ağırlık (kg)')
                          : (existing != null && _mergeMode == MergeMode.addOnTop
                              ? 'Eklenecek adet'
                              : 'Adet'),
                      suffixText: _isWeighted ? 'kg' : null,
                      border: const OutlineInputBorder(),
                      helperText: existing != null &&
                              _mergeMode == MergeMode.addOnTop &&
                              _quantity != null
                          ? 'Yeni toplam: ${ScaleBarcode.formatQuantity(existing.quantity + _quantity!, isWeighted: _isWeighted)}'
                          : null,
                    ),
                    validator: (v) {
                      final q = _isWeighted
                          ? ScaleBarcode.parseKgToGrams(v ?? '')
                          : int.tryParse(v?.trim() ?? '');
                      if (q == null || q <= 0) {
                        return _isWeighted
                            ? 'Geçerli bir ağırlık girin'
                            : 'Geçerli bir adet girin';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (_isWeighted) ...[
                        ActionChip(label: const Text('+1 kg'), onPressed: () => _bumpQty(1000)),
                        ActionChip(label: const Text('+5 kg'), onPressed: () => _bumpQty(5000)),
                        ActionChip(label: const Text('+10 kg'), onPressed: () => _bumpQty(10000)),
                      ] else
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
                  if (widget.includeVat) ...[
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
                              switch (rate) {
                                1 => '%1 (Gıda)',
                                10 => '%10',
                                20 => '%20 (Kozmetik)',
                                _ => '%$rate',
                              },
                            ),
                            selected: _vatRate == rate,
                            onSelected: (_) => setState(() => _vatRate = rate),
                          ),
                      ],
                    ),
                  ],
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
                      labelText: _priceMode == PriceMode.unit
                          ? (_isWeighted ? 'Kg alış fiyatı (₺/kg)' : 'Birim alış fiyatı (₺)')
                          : 'Satır toplamı (₺)',
                      border: const OutlineInputBorder(),
                      suffixText: _priceMode == PriceMode.unit && _isWeighted ? '₺/kg' : '₺',
                    ),
                    validator: (v) {
                      if (Money.parseToKurus(v ?? '') == null) return 'Geçerli bir tutar girin';
                      if (_priceMode == PriceMode.lineTotal && (_quantity ?? 0) <= 0) {
                        return _isWeighted ? 'Önce ağırlık girin' : 'Önce adet girin';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 6),
                  _buildComputedInfo(theme),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _pickExpiryDate,
                          icon: const Icon(Icons.event_outlined, size: 18),
                          label: Text(
                            _expiryDate == null
                                ? 'SKT ekle (opsiyonel)'
                                : 'SKT: ${DateFormat('dd.MM.yyyy').format(_expiryDate!)}',
                          ),
                        ),
                      ),
                      if (_expiryDate != null) ...[
                        const SizedBox(width: 6),
                        IconButton(
                          tooltip: 'SKT\'yi temizle',
                          onPressed: () => setState(() => _expiryDate = null),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ],
                  ),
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
            Text('Stok: ${ScaleBarcode.formatQuantity(p.currentStock, isWeighted: p.isWeighted)}'),
            Text('Son alış: ${last == null ? '-' : '${Money.format(last.unitPriceKurus, withSymbol: true)}${p.isWeighted ? '/kg' : ''} '
                '(${ScaleBarcode.formatQuantity(last.quantity, isWeighted: p.isWeighted)}, ${DateFormat('dd.MM.yyyy').format(last.date)})'}'),
            if (p.packSize != null) Text('Koli: ${p.packSize}'),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildNewProductFields() {
    final theme = Theme.of(context);
    final vatRate = _effectiveProductVatRate;
    final enteredSell = Money.parseToKurus(_sellPrice.text);
    final unitSuffix = _isWeighted ? '/kg' : '';
    final previewLines = <String>[];
    if (enteredSell != null && enteredSell > 0) {
      if (_sellPriceIncludesVat) {
        final net = Money.netFromGross(enteredSell, vatRate);
        final vat = enteredSell - net;
        previewLines.add(
          'Satış KDV hariç: ${Money.format(net, withSymbol: true)}$unitSuffix  •  '
          'KDV (%$vatRate): ${Money.format(vat, withSymbol: true)}',
        );
      } else {
        final vat = Money.vatFromNet(enteredSell, vatRate);
        final gross = enteredSell + vat;
        previewLines.add(
          'Satış KDV dahil (+%$vatRate): ${Money.format(gross, withSymbol: true)}$unitSuffix  •  '
          'KDV: ${Money.format(vat, withSymbol: true)}',
        );
      }
    }
    if (!widget.includeVat) {
      final grossPurchase = _unitKurus;
      if (grossPurchase != null && grossPurchase > 0) {
        final netPurchase = Money.netFromGross(grossPurchase, vatRate);
        final vatPurchase = grossPurchase - netPurchase;
        previewLines.add(
          'Ürün alış KDV hariç: ${Money.format(netPurchase, withSymbol: true)}$unitSuffix  •  '
          'KDV (%$vatRate): ${Money.format(vatPurchase, withSymbol: true)}',
        );
      }
    }

    return [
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
              decoration: InputDecoration(
                labelText: _sellPriceIncludesVat
                    ? (_isWeighted ? 'Satış fiyatı (KDV dahil/kg)' : 'Satış fiyatı (KDV dahil)')
                    : (_isWeighted ? 'Satış fiyatı (KDV hariç/kg)' : 'Satış fiyatı (KDV hariç)'),
                suffixText: _isWeighted ? '₺/kg' : '₺',
                border: const OutlineInputBorder(),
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
              validator: (v) {
                if (v == null || v.trim().isEmpty) return null;
                final n = int.tryParse(v.trim());
                if (n == null || n <= 0) return 'Geçersiz sayı';
                return null;
              },
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: true, label: Text('Satış KDV dahil')),
          ButtonSegment(value: false, label: Text('Satış KDV hariç')),
        ],
        selected: {_sellPriceIncludesVat},
        onSelectionChanged: (s) => setState(() => _sellPriceIncludesVat = s.first),
      ),
      if (!widget.includeVat) ...[
        const SizedBox(height: 8),
        Text('Ürün KDV oranı (fiş KDV\'siz, ürün kartı için)', style: theme.textTheme.labelMedium),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          children: [
            for (final rate in Product.supportedVatRates)
              ChoiceChip(
                label: Text(
                  switch (rate) {
                    1 => '%1 (Gıda)',
                    10 => '%10',
                    20 => '%20 (Kozmetik)',
                    _ => '%$rate',
                  },
                ),
                selected: _newProductVatRate == rate,
                onSelected: (_) => setState(() => _newProductVatRate = rate),
              ),
          ],
        ),
      ],
      if (previewLines.isNotEmpty) ...[
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final line in previewLines) Text(line, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ],
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Kiloluk / tartılı ürün (terazi)'),
        subtitle: const Text('Stok ve alış/satış gramaj (kg) olarak takip edilir'),
        value: _isWeighted,
        onChanged: (v) => setState(() => _isWeighted = v),
      ),
      const Divider(height: 16),
    ];
  }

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
