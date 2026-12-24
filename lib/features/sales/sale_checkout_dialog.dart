import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/money.dart';
import '../../domain/models.dart';
import 'sale_cart.dart';

class SaleCheckoutResult {
  const SaleCheckoutResult({
    required this.paymentMethod,
    required this.finalTotalKurus,
  });

  final PaymentMethod paymentMethod;
  final int finalTotalKurus;
}

/// Satış onay pop-up'ı: ürün sayısı, toplam, yuvarlama / son fiyat değiştirme ve
/// Nakit / Kredi Kartı seçimi.
Future<SaleCheckoutResult?> showSaleCheckoutDialog(
  BuildContext context, {
  required SaleCart cart,
}) {
  return showDialog<SaleCheckoutResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => SaleCheckoutDialog(cart: cart),
  );
}

class SaleCheckoutDialog extends StatefulWidget {
  const SaleCheckoutDialog({super.key, required this.cart});
  final SaleCart cart;

  @override
  State<SaleCheckoutDialog> createState() => _SaleCheckoutDialogState();
}

class _SaleCheckoutDialogState extends State<SaleCheckoutDialog> {
  late final TextEditingController _finalPrice;
  PaymentMethod _payment = PaymentMethod.cash;

  bool get _isCash => _payment == PaymentMethod.cash;
  int get _subtotal => _isCash ? widget.cart.netSubtotalKurus : widget.cart.subtotalKurus;
  int? get _parsedFinal => Money.parseToKurus(_finalPrice.text);

  @override
  void initState() {
    super.initState();
    _finalPrice = TextEditingController(text: Money.format(_subtotal));
    _finalPrice.addListener(() => setState(() {}));
  }

  void _onPaymentChanged(PaymentMethod next) {
    if (next == _payment) return;
    setState(() {
      _payment = next;
      _setFinalKurus(_subtotal);
    });
  }

  @override
  void dispose() {
    _finalPrice.dispose();
    super.dispose();
  }

  void _setFinalKurus(int kurus) {
    final safe = kurus < 0 ? 0 : kurus;
    _finalPrice.text = Money.format(safe);
    _finalPrice.selection = TextSelection.collapsed(offset: _finalPrice.text.length);
  }

  /// Liste toplamına göre akıllı "düzleme" hedef tutarları üretir.
  /// Örn: 61,00 ₺ -> [60,00 ₺]; 1.535,00 ₺ -> [1.530,00 ₺, 1.500,00 ₺].
  List<int> _flattenTargets() {
    if (_subtotal <= 0) return const [];
    const steps = [100, 500, 1000, 5000, 10000]; // 1, 5, 10, 50, 100 ₺
    final targets = <int>{};
    for (final s in steps) {
      if (s >= _subtotal) continue;
      final t = (_subtotal ~/ s) * s;
      // %20'den fazla indirim yapan aşırı hedefleri gösterme (ör. 61 -> 50 olmasın)
      if (t > 0 && t < _subtotal && (_subtotal - t) * 5 <= _subtotal) {
        targets.add(t);
      }
    }
    final sorted = targets.toList()..sort((a, b) => b.compareTo(a));
    return sorted.take(4).toList();
  }

  /// Liste toplamı zaten tam kat olsa bile (ör. 50,00 ₺, 100,00 ₺) hızlı indirim seçenekleri.
  List<int> _quickDiscountSteps() {
    if (_subtotal <= 0) return const [];
    const candidates = [100, 500, 1000, 5000]; // 1, 5, 10, 50 ₺
    return [
      for (final d in candidates)
        if (_subtotal > d && d * 5 <= _subtotal) d,
    ].take(3).toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final finalKurus = _parsedFinal;
    final diff = finalKurus == null ? null : finalKurus - _subtotal;
    final flattenTargets = _flattenTargets();
    final discountSteps = _quickDiscountSteps();

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: const Text('Satışı Onayla'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(child: Text('Ürün sayısı')),
                  Text(
                    '${widget.cart.totalPackageCount} ürün (${widget.cart.lineCount} kalem)',
                    style: theme.textTheme.titleSmall,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  const Expanded(child: Text('KDV hariç ara toplam')),
                  Text(Money.format(widget.cart.netSubtotalKurus, withSymbol: true)),
                ],
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _isCash
                          ? 'KDV (Nakit - KDV\'siz)'
                          : (widget.cart.vatBreakdown.isEmpty
                              ? 'Toplam KDV'
                              : 'Toplam KDV (${widget.cart.vatBreakdown.entries.map((e) => '%${e.key}: ${Money.format(e.value, withSymbol: true)}').join(', ')})'),
                    ),
                  ),
                  Text(Money.format(_isCash ? 0 : widget.cart.totalVatKurus, withSymbol: true)),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _isCash ? 'Liste toplamı (Nakit)' : 'Liste toplamı (KDV dahil)',
                    ),
                  ),
                  Text(
                    Money.format(_subtotal, withSymbol: true),
                    style: theme.textTheme.titleMedium,
                  ),
                ],
              ),
              const Divider(height: 20),
              Text('Ödeme yöntemi', style: theme.textTheme.labelLarge),
              const SizedBox(height: 6),
              SegmentedButton<PaymentMethod>(
                segments: const [
                  ButtonSegment(
                    value: PaymentMethod.cash,
                    label: Text('Nakit (KDV\'siz)'),
                    icon: Icon(Icons.payments_outlined),
                  ),
                  ButtonSegment(
                    value: PaymentMethod.card,
                    label: Text('Kredi Kartı (+KDV)'),
                    icon: Icon(Icons.credit_card),
                  ),
                ],
                selected: {_payment},
                onSelectionChanged: (s) => _onPaymentChanged(s.first),
              ),
              const SizedBox(height: 14),
              Text('Fiyat Düzleme / Değiştirme', style: theme.textTheme.labelLarge),
              const SizedBox(height: 6),
              TextField(
                controller: _finalPrice,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                onTap: () => _finalPrice.selection =
                    TextSelection(baseOffset: 0, extentOffset: _finalPrice.text.length),
                style: theme.textTheme.headlineSmall,
                decoration: const InputDecoration(
                  labelText: 'Son fiyat (tahsil edilecek)',
                  prefixIcon: Icon(Icons.edit_outlined),
                  suffixText: '₺',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final target in flattenTargets)
                    ActionChip(
                      label: Text('${Money.format(target, withSymbol: true)} düzle'),
                      onPressed: () => _setFinalKurus(target),
                    ),
                  if (flattenTargets.isEmpty)
                    for (final step in discountSteps)
                      ActionChip(
                        label: Text('-${step ~/ 100} ₺'),
                        onPressed: () => _setFinalKurus((finalKurus ?? _subtotal) - step),
                      ),
                  if (diff != 0)
                    ActionChip(
                      label: const Text('Orijinal'),
                      onPressed: () => _setFinalKurus(_subtotal),
                    ),
                ],
              ),
              if (diff != null && diff != 0) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.tertiaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Fiyat değişikliği: ${diff > 0 ? '+' : ''}${Money.format(diff, withSymbol: true)} '
                    '(gün sonu raporuna kaydedilir)',
                    style: theme.textTheme.bodyMedium,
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
        FilledButton.icon(
          onPressed: finalKurus == null || finalKurus < 0
              ? null
              : () => Navigator.pop(
                    context,
                    SaleCheckoutResult(
                      paymentMethod: _payment,
                      finalTotalKurus: finalKurus,
                    ),
                  ),
          icon: const Icon(Icons.check),
          label: Text(
            finalKurus == null
                ? 'Onayla'
                : 'Onayla (${Money.format(finalKurus, withSymbol: true)})',
          ),
        ),
      ],
    );
  }
}
