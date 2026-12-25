import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/barcode_scanner_view.dart';
import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../domain/models.dart';

/// Yeni ürün ekleme veya mevcut ürünü düzenleme/pasife alma paneli.
Future<Product?> showProductEditSheet(
  BuildContext context, {
  Product? product,
  String? initialBarcode,
  Future<String> Function()? onGenerateInternalBarcode,
}) {
  return showModalBottomSheet<Product>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => ProductEditSheet(
      product: product,
      initialBarcode: initialBarcode,
      onGenerateInternalBarcode: onGenerateInternalBarcode,
    ),
  );
}

class ProductEditSheet extends StatefulWidget {
  const ProductEditSheet({
    super.key,
    this.product,
    this.initialBarcode,
    this.onGenerateInternalBarcode,
  });

  final Product? product;
  final String? initialBarcode;
  final Future<String> Function()? onGenerateInternalBarcode;

  @override
  State<ProductEditSheet> createState() => _ProductEditSheetState();
}

class _ProductEditSheetState extends State<ProductEditSheet> {
  final _formKey = GlobalKey<FormState>();
  final _nameFocus = FocusNode();
  late final TextEditingController _barcode;
  late final TextEditingController _name;
  late final TextEditingController _purchasePrice;
  late final TextEditingController _sellPrice;
  late final TextEditingController _packSize;
  late int _vatRate;
  late bool _isWeighted;
  late bool _isActive;
  bool _sellPriceIncludesVat = false;

  bool get _isEdit => widget.product != null;

  @override
  void initState() {
    super.initState();
    final p = widget.product;
    final initialRaw = p?.barcode ?? widget.initialBarcode ?? '';
    final parsedScale = p == null ? ScaleBarcode.tryParse(initialRaw) : null;
    _barcode = TextEditingController(text: parsedScale?.productKey ?? initialRaw);
    _name = TextEditingController(text: p?.name ?? '');
    _purchasePrice = TextEditingController(
      text: p != null && p.purchasePriceKurus > 0 ? Money.format(p.purchasePriceKurus) : '',
    );
    _sellPrice = TextEditingController(
      text: p != null && p.sellingPriceKurus > 0 ? Money.format(p.sellingPriceKurus) : '',
    );
    _packSize = TextEditingController(text: p?.packSize?.toString() ?? '');
    _vatRate = p?.vatRate ?? 1;
    _isWeighted = p?.isWeighted ?? (parsedScale != null);
    _isActive = p?.isActive ?? true;
    _purchasePrice.addListener(_onPriceChanged);
    _sellPrice.addListener(_onPriceChanged);
  }

  void _onPriceChanged() => setState(() {});

  void _toggleSellVatMode(bool includesVat) {
    if (_sellPriceIncludesVat == includesVat) return;
    final current = Money.parseToKurus(_sellPrice.text);
    setState(() {
      _sellPriceIncludesVat = includesVat;
      if (current != null && current > 0) {
        final converted = includesVat
            ? Money.addVat(current, _vatRate)
            : Money.netFromGross(current, _vatRate);
        _sellPrice.text = Money.format(converted);
      }
    });
  }

  @override
  void dispose() {
    _nameFocus.dispose();
    _barcode.dispose();
    _name.dispose();
    _purchasePrice.dispose();
    _sellPrice.dispose();
    _packSize.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final packText = _packSize.text.trim();
    final pack = packText.isEmpty ? null : int.tryParse(packText);
    final purchaseText = _purchasePrice.text.trim();
    final purchaseKurus = purchaseText.isEmpty ? 0 : Money.parseToKurus(purchaseText)!;
    final sellText = _sellPrice.text.trim();
    final enteredSellKurus = sellText.isEmpty ? 0 : Money.parseToKurus(sellText)!;
    final sellKurus = _sellPriceIncludesVat
        ? Money.netFromGross(enteredSellKurus, _vatRate)
        : enteredSellKurus;
    final rawBarcode = _isEdit ? widget.product!.barcode : _barcode.text.trim();
    // Yeni üründe 13 haneli terazi etiketi girildiyse 7 haneli ürün anahtarını sakla.
    final scale = _isEdit ? null : ScaleBarcode.tryParse(rawBarcode);
    Navigator.pop(
      context,
      Product(
        barcode: scale?.productKey ?? rawBarcode,
        name: _name.text.trim(),
        sellingPriceKurus: sellKurus,
        purchasePriceKurus: purchaseKurus,
        currentStock: widget.product?.currentStock ?? 0,
        packSize: pack,
        vatRate: _vatRate,
        isWeighted: _isWeighted || scale != null,
        isActive: _isActive,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = widget.product;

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
                  Text(_isEdit ? 'Ürünü Düzenle' : 'Yeni Ürün', style: theme.textTheme.titleLarge),
                  if (_isEdit) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Barkod: ${p!.barcode}  •  Mevcut stok: '
                      '${ScaleBarcode.formatQuantity(p.currentStock, isWeighted: p.isWeighted)}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (!_isEdit) ...[
                    TextFormField(
                      controller: _barcode,
                      autofocus: _barcode.text.isEmpty,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: 'Barkod *',
                        prefixIcon: const Icon(Icons.qr_code),
                        suffixIcon: IconButton(
                          tooltip: 'Kamera ile barkod okut',
                          icon: const Icon(Icons.qr_code_scanner),
                          onPressed: () async {
                            final code = await scanSingleBarcode(context, title: 'Ürün Barkodu Okut');
                            if (code == null || !mounted) return;
                            final scale = ScaleBarcode.tryParse(code);
                            setState(() {
                              _barcode.text = scale?.productKey ?? code;
                              if (scale != null) _isWeighted = true;
                            });
                          },
                        ),
                        border: const OutlineInputBorder(),
                      ),
                      validator: (v) =>
                          (v == null || v.trim().isEmpty) ? 'Barkod zorunlu' : null,
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: ActionChip(
                        avatar: const Icon(Icons.tag, size: 18),
                        label: const Text('Barkodsuz ürün (otomatik kod üret)'),
                        onPressed: () async {
                          final code = await (widget.onGenerateInternalBarcode?.call() ??
                              Future.value(
                                '20${(DateTime.now().millisecondsSinceEpoch % 9000 + 1000)}',
                              ));
                          if (!mounted) return;
                          setState(() => _barcode.text = code);
                          _nameFocus.requestFocus();
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  TextFormField(
                    controller: _name,
                    focusNode: _nameFocus,
                    autofocus: _isEdit || _barcode.text.isNotEmpty,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Ürün adı *',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) =>
                        (v == null || v.trim().isEmpty) ? 'Ürün adı zorunlu' : null,
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _purchasePrice,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                          textInputAction: TextInputAction.next,
                          decoration: InputDecoration(
                            labelText: _isWeighted
                                ? 'Alış fiyatı (KDV hariç/kg)'
                                : 'Alış fiyatı (KDV hariç)',
                            suffixText: _isWeighted ? '₺/kg' : '₺',
                            border: const OutlineInputBorder(),
                          ),
                          validator: (v) => (v != null &&
                                  v.trim().isNotEmpty &&
                                  Money.parseToKurus(v) == null)
                              ? 'Geçersiz tutar'
                              : null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: _sellPrice,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                          textInputAction: TextInputAction.next,
                          decoration: InputDecoration(
                            labelText: _sellPriceIncludesVat
                                ? (_isWeighted
                                    ? 'Satış fiyatı (KDV dahil/kg)'
                                    : 'Satış fiyatı (KDV dahil)')
                                : (_isWeighted
                                    ? 'Satış fiyatı (KDV hariç/kg)'
                                    : 'Satış fiyatı (KDV hariç)'),
                            suffixText: _isWeighted ? '₺/kg' : '₺',
                            border: const OutlineInputBorder(),
                          ),
                          validator: (v) => (v != null &&
                                  v.trim().isNotEmpty &&
                                  Money.parseToKurus(v) == null)
                              ? 'Geçersiz tutar'
                              : null,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _packSize,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _submit(),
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
                  const SizedBox(height: 10),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('Satış KDV hariç')),
                      ButtonSegment(value: true, label: Text('Satış KDV dahil')),
                    ],
                    selected: {_sellPriceIncludesVat},
                    onSelectionChanged: (s) => _toggleSellVatMode(s.first),
                  ),
                  const SizedBox(height: 10),
                  Text('KDV oranı', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 6),
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 0, label: Text('%0')),
                      ButtonSegment(value: 1, label: Text('%1')),
                      ButtonSegment(value: 10, label: Text('%10')),
                      ButtonSegment(value: 20, label: Text('%20')),
                    ],
                    selected: {_vatRate},
                    onSelectionChanged: (s) => setState(() => _vatRate = s.first),
                  ),
                  ..._buildVatPreview(theme),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Kiloluk / tartılı ürün (terazi)'),
                    subtitle: Text(
                      _isEdit && p!.currentStock != 0
                          ? 'Mevcut stoğu olan üründe adet/kg türü değiştirilemez'
                          : 'Stok ve satış gramaj (kg) olarak takip edilir',
                    ),
                    value: _isWeighted,
                    onChanged: _isEdit && p!.currentStock != 0
                        ? null
                        : (v) => setState(() => _isWeighted = v),
                  ),
                  if (_isEdit) ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Aktif ürün'),
                      subtitle: const Text('Pasif ürünler standart aramada gizlenir'),
                      value: _isActive,
                      onChanged: (v) => setState(() => _isActive = v),
                    ),
                  ],
                  const SizedBox(height: 14),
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
                          icon: const Icon(Icons.save),
                          label: Text(_isEdit ? 'Değişiklikleri kaydet' : 'Ürünü kaydet'),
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

  List<Widget> _buildVatPreview(ThemeData theme) {
    final purchaseNet = Money.parseToKurus(_purchasePrice.text);
    final sellEntered = Money.parseToKurus(_sellPrice.text);
    final lines = <String>[];
    final unitSuffix = _isWeighted ? '/kg' : '';
    if (purchaseNet != null && purchaseNet > 0) {
      final vat = Money.vatFromNet(purchaseNet, _vatRate);
      final gross = purchaseNet + vat;
      lines.add(
        'Alış KDV dahil (+%$_vatRate): ${Money.format(gross, withSymbol: true)}$unitSuffix '
        '(KDV: ${Money.format(vat, withSymbol: true)})',
      );
    }
    if (sellEntered != null && sellEntered > 0) {
      if (_sellPriceIncludesVat) {
        final net = Money.netFromGross(sellEntered, _vatRate);
        final vat = sellEntered - net;
        lines.add(
          'Satış KDV hariç: ${Money.format(net, withSymbol: true)}$unitSuffix  •  '
          'KDV (+%$_vatRate): ${Money.format(vat, withSymbol: true)}',
        );
      } else {
        final vat = Money.vatFromNet(sellEntered, _vatRate);
        final gross = sellEntered + vat;
        lines.add(
          'Satış KDV dahil (+%$_vatRate): ${Money.format(gross, withSymbol: true)}$unitSuffix '
          '(KDV: ${Money.format(vat, withSymbol: true)})',
        );
      }
    }
    if (lines.isEmpty) return const [];
    return [
      const SizedBox(height: 8),
      Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in lines) Text(line, style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    ];
  }
}
