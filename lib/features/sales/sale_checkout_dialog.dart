import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/money.dart';
import '../../domain/models.dart';
import 'sale_cart.dart';

class SaleCheckoutResult {
  const SaleCheckoutResult({
    required this.paymentMethod,
    required this.finalTotalKurus,
    int? cashAmountKurus,
    int? cardAmountKurus,
  })  : cashAmountKurus = cashAmountKurus ??
            (paymentMethod == PaymentMethod.cash ? finalTotalKurus : 0),
        cardAmountKurus = cardAmountKurus ??
            (paymentMethod == PaymentMethod.card ? finalTotalKurus : 0);

  final PaymentMethod paymentMethod;
  final int finalTotalKurus;
  final int cashAmountKurus;
  final int cardAmountKurus;
}

/// Satış onay pop-up'ı: ürün sayısı, toplam, yuvarlama / son fiyat değiştirme ve
/// Nakit / Kredi Kartı / Parçalı (Nakit + Kart) seçimi.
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
  late final TextEditingController _cashCtrl;
  late final TextEditingController _cardCtrl;
  PaymentMethod _payment = PaymentMethod.cash;
  bool _updatingSplit = false;

  int get _subtotal => widget.cart.subtotalKurus;
  int? get _parsedFinal => Money.parseToKurus(_finalPrice.text);
  int? get _parsedCash => _cashCtrl.text.trim().isEmpty ? 0 : Money.parseToKurus(_cashCtrl.text);
  int? get _parsedCard => _cardCtrl.text.trim().isEmpty ? 0 : Money.parseToKurus(_cardCtrl.text);

  @override
  void initState() {
    super.initState();
    _finalPrice = TextEditingController(text: Money.format(_subtotal));
    _cashCtrl = TextEditingController();
    _cardCtrl = TextEditingController();
    _finalPrice.addListener(_onFinalPriceChanged);
  }

  @override
  void dispose() {
    _finalPrice.removeListener(_onFinalPriceChanged);
    _finalPrice.dispose();
    _cashCtrl.dispose();
    _cardCtrl.dispose();
    super.dispose();
  }

  void _onFinalPriceChanged() {
    if (_payment == PaymentMethod.split && !_updatingSplit) {
      final total = _parsedFinal;
      if (total != null && total >= 0) {
        final currentCash = (_parsedCash ?? 0).clamp(0, total);
        _setSplitValues(cash: currentCash, card: total - currentCash);
      }
    }
    setState(() {});
  }

  void _setSplitValues({required int cash, required int card}) {
    _updatingSplit = true;
    _cashCtrl.text = Money.format(cash);
    _cardCtrl.text = Money.format(card);
    _updatingSplit = false;
  }

  void _onPaymentChanged(PaymentMethod next) {
    setState(() {
      _payment = next;
      if (next == PaymentMethod.split) {
        final total = _parsedFinal ?? _subtotal;
        // Varsayılan: yarı yarıya (tam liraya yuvarlanmış nakit + kalan kart)
        final halfCash = ((total ~/ 2) ~/ 100) * 100;
        _setSplitValues(cash: halfCash, card: total - halfCash);
      }
    });
  }

  void _onCashEdited(String value) {
    if (_updatingSplit) return;
    final total = _parsedFinal;
    final cash = value.trim().isEmpty ? 0 : Money.parseToKurus(value);
    if (total != null && cash != null && cash >= 0 && cash <= total) {
      _updatingSplit = true;
      _cardCtrl.text = Money.format(total - cash);
      _updatingSplit = false;
    }
    setState(() {});
  }

  void _onCardEdited(String value) {
    if (_updatingSplit) return;
    final total = _parsedFinal;
    final card = value.trim().isEmpty ? 0 : Money.parseToKurus(value);
    if (total != null && card != null && card >= 0 && card <= total) {
      _updatingSplit = true;
      _cashCtrl.text = Money.format(total - card);
      _updatingSplit = false;
    }
    setState(() {});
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

    final isSplit = _payment == PaymentMethod.split;
    final cashKurus = _parsedCash;
    final cardKurus = _parsedCard;
    String? splitError;
    if (isSplit && finalKurus != null) {
      if (cashKurus == null || cardKurus == null) {
        splitError = 'Geçerli bir nakit ve kart tutarı girin.';
      } else if (cashKurus < 0 || cardKurus < 0) {
        splitError = 'Tutarlar 0\'dan küçük olamaz.';
      } else if (cashKurus + cardKurus != finalKurus) {
        splitError =
            'Nakit + Kart toplamı (${Money.format(cashKurus + cardKurus, withSymbol: true)}) '
            'son fiyatla (${Money.format(finalKurus, withSymbol: true)}) eşleşmiyor.';
      }
    }
    final canConfirm = finalKurus != null &&
        finalKurus >= 0 &&
        (!isSplit || (cashKurus != null && cardKurus != null && splitError == null));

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
                  const Expanded(child: Text('Liste toplamı')),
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
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: PaymentMethod.cash,
                    label: Text('Nakit'),
                    icon: Icon(Icons.payments_outlined),
                  ),
                  ButtonSegment(
                    value: PaymentMethod.card,
                    label: Text('Kredi Kartı'),
                    icon: Icon(Icons.credit_card),
                  ),
                  ButtonSegment(
                    value: PaymentMethod.split,
                    label: Text('Parçalı'),
                    icon: Icon(Icons.call_split),
                  ),
                ],
                selected: {_payment},
                onSelectionChanged: (s) => _onPaymentChanged(s.first),
              ),
              if (isSplit) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _cashCtrl,
                        onChanged: _onCashEdited,
                        onTap: () => _cashCtrl.selection =
                            TextSelection(baseOffset: 0, extentOffset: _cashCtrl.text.length),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                        decoration: const InputDecoration(
                          labelText: 'Nakit',
                          suffixText: '₺',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _cardCtrl,
                        onChanged: _onCardEdited,
                        onTap: () => _cardCtrl.selection =
                            TextSelection(baseOffset: 0, extentOffset: _cardCtrl.text.length),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                        decoration: const InputDecoration(
                          labelText: 'Kredi Kartı',
                          suffixText: '₺',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                if (splitError != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    splitError,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
                ],
              ],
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
          onPressed: !canConfirm
              ? null
              : () {
                  PaymentMethod method = _payment;
                  int cashAmt = finalKurus;
                  int cardAmt = 0;
                  if (isSplit) {
                    cashAmt = cashKurus!;
                    cardAmt = cardKurus!;
                    if (cashAmt == 0 && cardAmt > 0) {
                      method = PaymentMethod.card;
                    } else if (cardAmt == 0) {
                      method = PaymentMethod.cash;
                    }
                  } else if (_payment == PaymentMethod.card) {
                    cashAmt = 0;
                    cardAmt = finalKurus;
                  }
                  Navigator.pop(
                    context,
                    SaleCheckoutResult(
                      paymentMethod: method,
                      finalTotalKurus: finalKurus,
                      cashAmountKurus: cashAmt,
                      cardAmountKurus: cardAmt,
                    ),
                  );
                },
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
