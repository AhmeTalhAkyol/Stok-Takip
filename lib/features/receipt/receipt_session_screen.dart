import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../core/barcode_scanner_view.dart';
import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../core/scan_beep.dart';
import '../../data/draft_store.dart';
import '../../data/product_repository.dart';
import '../../data/receipt_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';
import 'line_entry_sheet.dart';
import 'receipt_confirm_sheet.dart';
import 'receipt_draft.dart';

/// Taslak fiş oturumu: üstte kamera, altta satırlar ve genel toplam.
/// Tablette kamera solda, liste sağda.
class ReceiptSessionScreen extends StatefulWidget {
  const ReceiptSessionScreen({super.key, required this.draft});
  final ReceiptDraft draft;

  @override
  State<ReceiptSessionScreen> createState() => _ReceiptSessionScreenState();
}

class _ReceiptSessionScreenState extends State<ReceiptSessionScreen> {
  // Android'de varsayılan bundled (çevrim dışı) ML Kit modeli kullanılır.
  // 2 kare doğrulaması + tekrar engelleme BarcodeStabilizer ile yapılır.
  final MobileScannerController? _scanner = isCameraScannerSupported
      ? MobileScannerController(
          detectionSpeed: DetectionSpeed.normal,
          detectionTimeoutMs: 100,
          autoZoom: true,
          formats: BarcodeValidator.retailFormats,
        )
      : null;
  final _stabilizer = BarcodeStabilizer();
  final _manualController = TextEditingController();
  final _manualFocus = FocusNode();

  bool _busy = false; // panel açıkken yeni okumaları yok say
  String? _lastCode;
  DateTime _resumedAt = DateTime.fromMillisecondsSinceEpoch(0);

  ReceiptDraft get draft => widget.draft;
  late final DraftStore _draftStore = context.read<DraftStore>();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    // Her değişiklikte taslak diske yazılır (uygulama kapansa da kaybolmaz).
    draft.addListener(_persistDraft);
    WidgetsBinding.instance.addPostFrameCallback((_) => _persistDraft());
  }

  void _persistDraft() {
    if (!_saving) _draftStore.save(draft);
  }

  @override
  void dispose() {
    draft.removeListener(_persistDraft);
    _scanner.safeDispose();
    _manualController.dispose();
    _manualFocus.dispose();
    super.dispose();
  }

  void _onValidBarcode(String code) {
    if (_busy) return;
    // Kamera devam ettiğinde aynı ürün hâlâ kadrajdaysa hemen tekrar tetiklenmesin.
    if (code == _lastCode &&
        DateTime.now().difference(_resumedAt) < const Duration(milliseconds: 3500)) {
      return;
    }
    ScanBeep.play();
    _handleBarcode(code, fromCamera: true);
  }

  /// Bluetooth okuyucu (HID) veya elle girilen barkod.
  void _onManualSubmit(String value) {
    final code = value.trim();
    _manualController.clear();
    if (code.isEmpty || _busy) return;
    _handleBarcode(code, fromCamera: false).then((_) {
      if (mounted) _manualFocus.requestFocus();
    });
  }

  /// Listedeki satıra dokununca düzenleme paneli açılır.
  void _onLineTap(String barcode) {
    if (_busy) return;
    _handleBarcode(barcode, fromCamera: true);
  }

  Future<void> _handleBarcode(String code, {required bool fromCamera}) async {
    _busy = true;
    _lastCode = code;
    if (fromCamera) await _scanner.safePause();
    try {
      await _showLineSheet(code);
    } finally {
      _busy = false;
      if (fromCamera && mounted) {
        _resumedAt = DateTime.now();
        _stabilizer.markResumed();
        await _scanner.safeStart();
      }
    }
  }

  /// Barkod paneli: ürün bilgisi / yeni ürün, adet/ağırlık, fiyat, birleştirme seçeneği.
  /// Terazi etiketi okutulduysa 7 haneli ürün anahtarı ve gramaj otomatik çözülür.
  Future<void> _showLineSheet(String code) async {
    final repo = context.read<ProductRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final scale = ScaleBarcode.tryParse(code);
    final lookupBarcode = scale?.productKey ?? code;
    final product = await repo.getByBarcode(lookupBarcode);
    final last = product == null ? null : await repo.lastPurchase(lookupBarcode);
    if (!mounted) return;
    final result = await showLineEntrySheet(
      context,
      barcode: lookupBarcode,
      product: product,
      lastPurchase: last,
      existingLine: draft.lineFor(lookupBarcode),
      initialWeightGrams: scale?.weightGrams,
      includeVat: draft.isInvoice,
    );
    if (result == null) return;
    if (result.newProduct != null) {
      try {
        await repo.insert(result.newProduct!);
      } catch (e) {
        messenger.showSnackBar(SnackBar(content: Text('Ürün oluşturulamadı: $e')));
        return;
      }
    } else if (product != null) {
      final prevGross = last?.unitPriceKurus ??
          (product.purchasePriceKurus > 0 ? product.purchasePriceWithVatKurus : null);
      final newGross = result.unitPriceKurus;
      var updatedSellingNet = product.sellingPriceKurus;

      if (prevGross != null && prevGross > 0 && newGross != prevGross && mounted) {
        final pickedSellGross = await _promptSellingPriceUpdate(
          product: product,
          prevGross: prevGross,
          newGross: newGross,
        );
        if (pickedSellGross != null) {
          // Ürün kartındaki vatRate taslak aşamasında değişmediği için net satış fiyatı
          // her zaman product.vatRate üzerinden hesaplanmalıdır.
          updatedSellingNet = Money.netFromGross(pickedSellGross, product.vatRate);
          if (mounted) {
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  '${product.name} satış fiyatı güncellendi: '
                  '${Money.format(pickedSellGross, withSymbol: true)}${product.isWeighted ? '/kg' : ''}',
                ),
              ),
            );
          }
        }
      }

      // Alış fiyatı ve KDV değişikliği yalnızca fiş onaylandığında (confirmReceipt) kaydedilir;
      // taslak aşamasında yalnızca kullanıcı açıkça satış fiyatını güncellediyse ürün kartı güncellenir.
      if (updatedSellingNet != product.sellingPriceKurus) {
        await repo.update(Product(
          barcode: product.barcode,
          name: product.name,
          sellingPriceKurus: updatedSellingNet,
          purchasePriceKurus: product.purchasePriceKurus,
          currentStock: product.currentStock,
          packSize: product.packSize,
          vatRate: product.vatRate,
          isWeighted: product.isWeighted,
          isActive: product.isActive,
        ));
      }
    }
    if (result.mergeMode == MergeMode.addOnTop && draft.lineFor(lookupBarcode) != null) {
      draft.addToLine(
        lookupBarcode,
        result.quantity,
        result.unitPriceKurus,
        vatRate: result.vatRate,
        expiryDate: result.expiryDate,
      );
    } else {
      draft.putLine(DraftLine(
        barcode: lookupBarcode,
        productName: result.productName,
        quantity: result.quantity,
        unitPriceKurus: result.unitPriceKurus,
        isWeighted: result.isWeighted,
        vatRate: result.vatRate,
        expiryDate: result.expiryDate,
      ));
    }
  }
  /// Alış fiyatı önceki alışa göre değiştiyse satış fiyatını güncelleme önerisi sunar.
  /// Kullanıcı onaylarsa yeni KDV dahil satış fiyatını (kuruş), vazgeçerse `null` döner.
  Future<int?> _promptSellingPriceUpdate({
    required Product product,
    required int prevGross,
    required int newGross,
  }) async {
    final pct = (((newGross - prevGross) * 100) / prevGross).round();
    final increased = newGross > prevGross;
    final currentSellGross = product.sellingPriceWithVatKurus;
    final suggestedGross = currentSellGross > 0
        ? (((currentSellGross * newGross + prevGross ~/ 2) ~/ prevGross + 25) ~/ 50) * 50
        : 0;
    final ctrl = TextEditingController(
      text: suggestedGross > 0 ? Money.format(suggestedGross) : '',
    );
    final unitSuffix = product.isWeighted ? '₺/kg' : '₺';

    final res = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(
              increased ? Icons.trending_up : Icons.trending_down,
              color: increased
                  ? Theme.of(ctx).colorScheme.error
                  : Theme.of(ctx).colorScheme.primary,
            ),
            const SizedBox(width: 8),
            const Expanded(child: Text('Alış Fiyatı Değişti')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(product.name, style: Theme.of(ctx).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              'Önceki alış: ${Money.format(prevGross, withSymbol: true)}${product.isWeighted ? '/kg' : ''}\n'
              'Yeni alış: ${Money.format(newGross, withSymbol: true)}${product.isWeighted ? '/kg' : ''} '
              '(${pct >= 0 ? '+' : ''}%$pct)',
            ),
            if (currentSellGross > 0) ...[
              const SizedBox(height: 4),
              Text(
                'Mevcut satış (KDV dahil): '
                '${Money.format(currentSellGross, withSymbol: true)}${product.isWeighted ? '/kg' : ''}',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
              onTap: () => ctrl.selection =
                  TextSelection(baseOffset: 0, extentOffset: ctrl.text.length),
              decoration: InputDecoration(
                labelText: 'Yeni satış fiyatı (KDV dahil)',
                suffixText: unitSuffix,
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Aynı Kalsın'),
          ),
          FilledButton(
            onPressed: () {
              final parsed = Money.parseToKurus(ctrl.text);
              if (parsed != null && parsed >= 0) Navigator.pop(ctx, parsed);
            },
            child: const Text('Satış Fiyatını Güncelle'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return res;
  }

  /// Fiş onayı: dip toplam karşılaştırılır, sonra tek transaction ile kaydedilir.
  Future<void> _confirmReceipt() async {
    if (_busy) return;
    _busy = true;
    final receipts = context.read<ReceiptRepository>();
    final sync = context.read<SupabaseSyncService>();
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    await _scanner.safePause();
    var saved = false;
    try {
      if (!mounted) return;
      final total = await showReceiptConfirmSheet(context, draft);
      if (total == null) return;
      final (receipt, entries) = draft.toRecords(totalAmountKurus: total);
      _saving = true;
      await receipts.confirmReceipt(receipt, entries);
      await _draftStore.clear();
      // İnternet ve Supabase ayarı varsa fişi arka planda hemen gönder (bekletmeden).
      sync.tryAutoSync();
      saved = true;
      messenger.showSnackBar(SnackBar(
        content: Text('Fiş kaydedildi: ${entries.length} kalem, '
            '${Money.format(draft.totalKurus, withSymbol: true)}'),
      ));
      navigator.pop(true);
    } catch (e) {
      _saving = false;
      messenger.showSnackBar(SnackBar(
        content: Text('Kayıt başarısız, hiçbir değişiklik yapılmadı: $e'),
        backgroundColor: Colors.red,
      ));
    } finally {
      _busy = false;
      if (!saved && mounted) {
        _resumedAt = DateTime.now();
        await _scanner.safeStart();
      }
    }
  }

  Future<bool> _confirmDiscard() async {
    if (draft.isEmpty) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Taslak silinsin mi?'),
        content: Text('${draft.lines.length} satırlık taslak fiş kaydedilmeden kapatılacak.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Vazgeç')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sil ve çık')),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        if (await _confirmDiscard()) {
          await _draftStore.clear();
          navigator.pop(false);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('${draft.docType.label}: ${draft.supplierName}'),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(20),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '${DateFormat('dd.MM.yyyy').format(draft.receiptDate)}'
                '${draft.receiptNo == null ? '' : '  •  No: ${draft.receiptNo}'}',
              ),
            ),
          ),
          actions: [
            if (isCameraScannerSupported)
              IconButton(
                tooltip: 'Fener',
                icon: const Icon(Icons.flashlight_on_outlined),
                onPressed: () => _scanner.safeToggleTorch(),
              ),
          ],
        ),
        body: wide
            ? Row(children: [
                Expanded(child: _buildScannerArea()),
                const VerticalDivider(width: 1),
                Expanded(child: _buildLinesArea()),
              ])
            : Column(children: [
                Expanded(flex: 4, child: _buildScannerArea()),
                Expanded(flex: 5, child: _buildLinesArea()),
              ]),
      ),
    );
  }

  Widget _buildScannerArea() {
    return Column(
      children: [
        Expanded(
          child: BarcodeScannerView(
            controller: _scanner,
            stabilizer: _stabilizer,
            onValidBarcode: _onValidBarcode,
            permissionDeniedMessage:
                'Kamera izni verilmedi. Barkodu aşağıdan elle veya Bluetooth okuyucuyla girebilirsiniz.',
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(8),
          child: TextField(
            controller: _manualController,
            focusNode: _manualFocus,
            textInputAction: TextInputAction.done,
            onSubmitted: _onManualSubmit,
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'Barkod gir / Bluetooth okuyucu',
              prefixIcon: Icon(Icons.keyboard),
              border: OutlineInputBorder(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLinesArea() {
    return ListenableBuilder(
      listenable: draft,
      builder: (context, _) {
        final theme = Theme.of(context);
        final lines = draft.lines;
        return Column(
          children: [
            Expanded(
              child: lines.isEmpty
                  ? const Center(child: Text('Henüz satır yok. Barkod okutun.'))
                  : ListView.separated(
                      itemCount: lines.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final l = lines[lines.length - 1 - i]; // en yeni üstte
                        return Dismissible(
                          key: ValueKey(l.barcode),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            color: theme.colorScheme.errorContainer,
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 16),
                            child: const Icon(Icons.delete_outline),
                          ),
                          onDismissed: (_) => draft.removeLine(l.barcode),
                          child: ListTile(
                            dense: true,
                            onTap: () => _onLineTap(l.barcode),
                            title: Text(l.productName),
                            subtitle: Text(
                              '${l.barcode}  •  '
                              '${ScaleBarcode.formatQuantity(l.quantity, isWeighted: l.isWeighted)} × '
                              '${Money.format(l.unitPriceKurus)}${l.isWeighted ? ' ₺/kg' : ''}'
                              '${draft.isInvoice && l.vatRate > 0 ? '  •  KDV %${l.vatRate} (${Money.format(l.vatKurus, withSymbol: true)})' : ''}'
                              '${l.expiryDate == null ? '' : '  •  SKT: ${DateFormat('dd.MM.yyyy').format(l.expiryDate!)}'}',
                            ),
                            trailing: Text(Money.format(l.lineTotalKurus, withSymbol: true),
                                style: theme.textTheme.titleSmall),
                          ),
                        );
                      },
                    ),
            ),
            Material(
              color: theme.colorScheme.surfaceContainerHigh,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              draft.isInvoice
                                  ? '${lines.length} kalem • KDV hariç: ${Money.format(draft.netTotalKurus, withSymbol: true)} • '
                                      'KDV: ${Money.format(draft.totalVatKurus, withSymbol: true)}'
                                  : '${lines.length} kalem • Fiş (KDV\'siz)',
                              style: theme.textTheme.labelMedium,
                            ),
                            Text('Toplam: ${Money.format(draft.totalKurus, withSymbol: true)}',
                                style: theme.textTheme.titleLarge),
                          ],
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: lines.isEmpty || _busy ? null : _confirmReceipt,
                        icon: const Icon(Icons.check),
                        label: Text(draft.isInvoice ? 'Faturayı Onayla' : 'Fişi Onayla'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
