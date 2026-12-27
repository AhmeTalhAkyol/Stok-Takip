import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../domain/models.dart';

enum WeightedEntryMode { gram, price }

/// Kiloluk (barkodsuz / tartılı) ürün için gram veya tutar (₺) üzerinden satış girişi.
/// Onaylandığında sepete eklenecek ağırlığı gram cinsinden döndürür.
Future<int?> showWeightedEntryDialog(
  BuildContext context, {
  required Product product,
  WeightedEntryMode initialMode = WeightedEntryMode.gram,
}) {
  return showDialog<int>(
    context: context,
    builder: (_) => WeightedEntryDialog(
      product: product,
      initialMode: initialMode,
    ),
  );
}

class WeightedEntryDialog extends StatefulWidget {
  const WeightedEntryDialog({
    super.key,
    required this.product,
    this.initialMode = WeightedEntryMode.gram,
  });

  final Product product;
  final WeightedEntryMode initialMode;

  @override
  State<WeightedEntryDialog> createState() => _WeightedEntryDialogState();
}

class _WeightedEntryDialogState extends State<WeightedEntryDialog> {
  late WeightedEntryMode _mode;
  final _ctrl = TextEditingController();

  int get _grossPerKgKurus => widget.product.sellingPriceWithVatKurus;
  bool get _canUsePriceMode => _grossPerKgKurus > 0;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode == WeightedEntryMode.price && !_canUsePriceMode
        ? WeightedEntryMode.gram
        : widget.initialMode;
    _ctrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  int? get _computedGrams {
    final text = _ctrl.text.trim();
    if (text.isEmpty) return null;
    if (_mode == WeightedEntryMode.gram) {
      final g = int.tryParse(text);
      return (g != null && g > 0) ? g : null;
    }
    if (!_canUsePriceMode) return null;
    final kurus = Money.parseToKurus(text);
    if (kurus == null || kurus <= 0) return null;
    final g = ScaleBarcode.gramsFromPriceKurus(kurus, _grossPerKgKurus);
    return g > 0 ? g : null;
  }

  int _computedLineTotalKurus(int grams) {
    final net = ScaleBarcode.lineTotalKurus(grams, widget.product.sellingPriceKurus);
    return net + Money.vatFromNet(net, widget.product.vatRate);
  }

  void _switchMode(WeightedEntryMode next) {
    if (_mode == next) return;
    final currentGrams = _computedGrams;
    setState(() {
      _mode = next;
      if (currentGrams != null && currentGrams > 0) {
        if (next == WeightedEntryMode.gram) {
          _ctrl.text = '$currentGrams';
        } else if (_canUsePriceMode) {
          _ctrl.text = Money.format(_computedLineTotalKurus(currentGrams));
        } else {
          _ctrl.clear();
        }
      } else {
        _ctrl.clear();
      }
      _ctrl.selection = TextSelection.collapsed(offset: _ctrl.text.length);
    });
  }

  void _setQuickValue(String value) {
    _ctrl.text = value;
    _ctrl.selection = TextSelection.collapsed(offset: value.length);
  }

  void _submit() {
    final grams = _computedGrams;
    if (grams != null && grams > 0) {
      Navigator.pop(context, grams);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final grams = _computedGrams;
    final totalKurus = grams == null ? null : _computedLineTotalKurus(grams);

    return AlertDialog(
      title: Text(widget.product.name),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _canUsePriceMode
                    ? 'Satış fiyatı: ${Money.format(_grossPerKgKurus, withSymbol: true)}/kg (KDV dahil)'
                    : 'Satış fiyatı tanımlı değil (0,00 ₺/kg)',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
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
                    enabled: _canUsePriceMode,
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (s) => _switchMode(s.first),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _ctrl,
                autofocus: true,
                keyboardType: _mode == WeightedEntryMode.gram
                    ? TextInputType.number
                    : const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: _mode == WeightedEntryMode.gram
                    ? [FilteringTextInputFormatter.digitsOnly]
                    : [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: _mode == WeightedEntryMode.gram ? 'Ağırlık (gram)' : 'Tutar (₺)',
                  hintText: _mode == WeightedEntryMode.gram ? 'ör. 250' : 'ör. 50',
                  suffixText: _mode == WeightedEntryMode.gram ? 'g' : '₺',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _mode == WeightedEntryMode.gram
                    ? [
                        for (final g in const [100, 250, 500, 1000])
                          ActionChip(
                            label: Text(g == 1000 ? '1 kg' : '$g g'),
                            onPressed: () => _setQuickValue('$g'),
                          ),
                      ]
                    : [
                        for (final tl in const [50, 100, 200, 500])
                          ActionChip(
                            label: Text('$tl ₺'),
                            onPressed: () => _setQuickValue('$tl'),
                          ),
                      ],
              ),
              if (grams != null && totalKurus != null) ...[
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
                      Text(
                        'Ağırlık: $grams g (${ScaleBarcode.formatQuantity(grams, isWeighted: true)})',
                        style: theme.textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Tutar: ${Money.format(totalKurus, withSymbol: true)}',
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
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgeç'),
        ),
        FilledButton(
          onPressed: grams == null ? null : _submit,
          child: const Text('Ekle'),
        ),
      ],
    );
  }
}
