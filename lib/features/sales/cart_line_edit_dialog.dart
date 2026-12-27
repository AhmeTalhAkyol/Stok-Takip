import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import 'sale_cart.dart';
import 'weighted_entry_dialog.dart';

class CartLineEditResult {
  const CartLineEditResult({
    this.delete = false,
    this.quantity,
    this.unitPriceKurus,
    this.vatRate,
  });

  const CartLineEditResult.delete()
      : delete = true,
        quantity = null,
        unitPriceKurus = null,
        vatRate = null;

  final bool delete;
  final int? quantity;
  final int? unitPriceKurus;
  final int? vatRate;
}

/// Sepetteki bir satırın miktar/ağırlık, birim fiyat ve KDV bilgilerini düzenleme diyaloğu.
Future<CartLineEditResult?> showCartLineEditDialog(
  BuildContext context, {
  required SaleCartLine line,
}) {
  return showDialog<CartLineEditResult>(
    context: context,
    builder: (_) => CartLineEditDialog(line: line),
  );
}

class CartLineEditDialog extends StatefulWidget {
  const CartLineEditDialog({super.key, required this.line});

  final SaleCartLine line;

  @override
  State<CartLineEditDialog> createState() => _CartLineEditDialogState();
}

class _CartLineEditDialogState extends State<CartLineEditDialog> {
  late final TextEditingController _qtyCtrl;
  late final TextEditingController _priceCtrl;
  late final String _initialPriceText;
  late int _vatRate;
  WeightedEntryMode _weightMode = WeightedEntryMode.gram;

  bool get _isWeighted => widget.line.isWeighted;

  @override
  void initState() {
    super.initState();
    _vatRate = widget.line.vatRate;
    final initialGross = Money.addVat(widget.line.unitPriceKurus, widget.line.vatRate);
    _initialPriceText = Money.format(initialGross);
    _qtyCtrl = TextEditingController(text: '${widget.line.quantity}');
    _priceCtrl = TextEditingController(text: _initialPriceText);
    _qtyCtrl.addListener(_refresh);
    _priceCtrl.addListener(_refresh);
  }

  void _refresh() => setState(() {});

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _priceCtrl.dispose();
    super.dispose();
  }

  int? get _parsedGrossUnitKurus => Money.parseToKurus(_priceCtrl.text);

  /// KDV hariç birim fiyat (kullanıcı fiyat ve KDV'ye dokunmadıysa orijinal net değeri korur).
  int? get _resolvedNetUnitKurus {
    final gross = _parsedGrossUnitKurus;
    if (gross == null || gross < 0) return null;
    if (_priceCtrl.text.trim() == _initialPriceText && _vatRate == widget.line.vatRate) {
      return widget.line.unitPriceKurus;
    }
    return Money.netFromGross(gross, _vatRate);
  }

  int? get _resolvedQuantity {
    final text = _qtyCtrl.text.trim();
    if (text.isEmpty) return null;
    if (!_isWeighted || _weightMode == WeightedEntryMode.gram) {
      final q = int.tryParse(text);
      return (q != null && q > 0) ? q : null;
    }
    final grossPerKg = _parsedGrossUnitKurus;
    if (grossPerKg == null || grossPerKg <= 0) return null;
    final targetKurus = Money.parseToKurus(text);
    if (targetKurus == null || targetKurus <= 0) return null;
    final g = ScaleBarcode.gramsFromPriceKurus(targetKurus, grossPerKg);
    return g > 0 ? g : null;
  }

  int? get _previewLineTotalKurus {
    final qty = _resolvedQuantity;
    final netUnit = _resolvedNetUnitKurus;
    if (qty == null || netUnit == null) return null;
    final netTotal = _isWeighted
        ? ScaleBarcode.lineTotalKurus(qty, netUnit)
        : qty * netUnit;
    return netTotal + Money.vatFromNet(netTotal, _vatRate);
  }

  void _switchWeightMode(WeightedEntryMode next) {
    if (_weightMode == next) return;
    final currentGrams = _resolvedQuantity;
    final previewTotal = _previewLineTotalKurus;
    setState(() {
      _weightMode = next;
      if (next == WeightedEntryMode.gram) {
        _qtyCtrl.text = currentGrams != null ? '$currentGrams' : '';
      } else {
        _qtyCtrl.text = previewTotal != null ? Money.format(previewTotal) : '';
      }
      _qtyCtrl.selection = TextSelection.collapsed(offset: _qtyCtrl.text.length);
    });
  }

  void _stepUnit(int delta) {
    final current = int.tryParse(_qtyCtrl.text.trim()) ?? widget.line.quantity;
    final next = (current + delta).clamp(1, 999999);
    _qtyCtrl.text = '$next';
    _qtyCtrl.selection = TextSelection.collapsed(offset: _qtyCtrl.text.length);
  }

  void _submit() {
    final qty = _resolvedQuantity;
    final netUnit = _resolvedNetUnitKurus;
    if (qty == null || netUnit == null) return;
    Navigator.pop(
      context,
      CartLineEditResult(
        quantity: qty,
        unitPriceKurus: netUnit,
        vatRate: _vatRate,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final qty = _resolvedQuantity;
    final netUnit = _resolvedNetUnitKurus;
    final lineTotal = _previewLineTotalKurus;
    final canSave = qty != null && netUnit != null;
    final canUsePriceMode = (_parsedGrossUnitKurus ?? 0) > 0;

    return AlertDialog(
      title: Text(widget.line.productName),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Barkod: ${widget.line.barcode}',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              if (_isWeighted) ...[
                SegmentedButton<WeightedEntryMode>(
                  segments: [
                    const ButtonSegment(
                      value: WeightedEntryMode.gram,
                      label: Text('Gram (g)'),
                      icon: Icon(Icons.scale_outlined),
                    ),
                    ButtonSegment(
                      value: WeightedEntryMode.price,
                      label: const Text('Fiyat (₺)'),
                      icon: const Icon(Icons.payments_outlined),
                      enabled: canUsePriceMode,
                    ),
                  ],
                  selected: {_weightMode},
                  onSelectionChanged: (s) => _switchWeightMode(s.first),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _qtyCtrl,
                  autofocus: true,
                  keyboardType: _weightMode == WeightedEntryMode.gram
                      ? TextInputType.number
                      : const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: _weightMode == WeightedEntryMode.gram
                      ? [FilteringTextInputFormatter.digitsOnly]
                      : [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: _weightMode == WeightedEntryMode.gram
                        ? 'Ağırlık (gram)'
                        : 'Hedef tutar (₺)',
                    suffixText: _weightMode == WeightedEntryMode.gram ? 'g' : '₺',
                    border: const OutlineInputBorder(),
                  ),
                ),
              ] else ...[
                Row(
                  children: [
                    IconButton.outlined(
                      tooltip: 'Azalt',
                      onPressed: () => _stepUnit(-1),
                      icon: const Icon(Icons.remove),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _qtyCtrl,
                        autofocus: true,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        textInputAction: TextInputAction.next,
                        textAlign: TextAlign.center,
                        decoration: const InputDecoration(
                          labelText: 'Adet',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.outlined(
                      tooltip: 'Artır',
                      onPressed: () => _stepUnit(1),
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _priceCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: _isWeighted
                      ? 'Kg satış fiyatı (KDV dahil)'
                      : 'Birim satış fiyatı (KDV dahil)',
                  suffixText: _isWeighted ? '₺/kg' : '₺',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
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
              if (qty != null && lineTotal != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_isWeighted)
                        Text(
                          'Ağırlık: $qty g (${ScaleBarcode.formatQuantity(qty, isWeighted: true)})',
                          style: theme.textTheme.bodySmall,
                        ),
                      Text(
                        'Satır toplamı: ${Money.format(lineTotal, withSymbol: true)}',
                        style: theme.textTheme.titleSmall,
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, const CartLineEditResult.delete()),
          style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
          child: const Text('Satırı Sil'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgeç'),
        ),
        FilledButton(
          onPressed: canSave ? _submit : null,
          child: const Text('Kaydet'),
        ),
      ],
    );
  }
}
