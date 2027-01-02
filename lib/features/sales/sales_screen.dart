import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../core/barcode_scanner_view.dart';
import '../../core/money.dart';
import '../../core/role_controller.dart';
import '../../core/scale_barcode.dart';
import '../../core/scan_beep.dart';
import '../../data/product_repository.dart';
import '../../data/sale_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';
import '../product_search/product_edit_sheet.dart';
import 'cart_line_edit_dialog.dart';
import 'sale_cart.dart';
import 'sale_checkout_dialog.dart';
import 'sales_report_screen.dart';
import 'weighted_entry_dialog.dart';

/// Ayrı Satış sekmesi: arka arkaya seri barkod okutma (kamera + Bluetooth HID),
/// terazi etiketinden otomatik gramaj çözme, onay pop-up'ı ile stok düşme ve
/// Supabase'e anında senkronizasyon.
class SalesScreen extends StatefulWidget {
  const SalesScreen({super.key, required this.isActive});

  /// Yalnızca Satış sekmesi açıkken kamerayı aktif tutar (Mal Kabul ile çakışmasın).
  final bool isActive;

  @override
  State<SalesScreen> createState() => _SalesScreenState();
}

class _SalesScreenState extends State<SalesScreen> {
  final MobileScannerController? _scanner = isCameraScannerSupported
      ? MobileScannerController(
          autoStart: false,
          detectionSpeed: DetectionSpeed.normal,
          detectionTimeoutMs: 100,
          autoZoom: true,
          formats: BarcodeValidator.retailFormats,
        )
      : null;
  final _stabilizer = BarcodeStabilizer();
  final _cart = SaleCart();
  final List<HeldCart> _heldCarts = [];
  final _manualController = TextEditingController();
  final _manualFocus = FocusNode();

  bool _busy = false;
  String? _lastCode;
  DateTime _lastScanAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    if (widget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scanner.safeStart());
    }
  }

  @override
  void didUpdateWidget(covariant SalesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive != widget.isActive) {
      if (widget.isActive) {
        _stabilizer.markResumed();
        _scanner.safeStart();
      } else {
        _scanner.safeStop();
      }
    }
  }

  @override
  void dispose() {
    _scanner.safeDispose();
    _cart.dispose();
    _manualController.dispose();
    _manualFocus.dispose();
    super.dispose();
  }

  void _onValidBarcode(String code) {
    if (_busy) return;
    if (code == _lastCode &&
        DateTime.now().difference(_lastScanAt) < const Duration(milliseconds: 3500)) {
      return;
    }
    _lastCode = code;
    _lastScanAt = DateTime.now();
    ScanBeep.play();
    _addBarcode(code);
  }

  void _onManualSubmit(String value) {
    final code = value.trim();
    _manualController.clear();
    if (code.isEmpty || _busy) return;
    // Yalnızca rakam değilse doğrudan isimle arama penceresini o kelimeyle aç.
    if (!RegExp(r'^\d+$').hasMatch(code)) {
      _searchAndAddByName(initialQuery: code);
      return;
    }
    _addBarcode(code).then((_) {
      if (mounted) _manualFocus.requestFocus();
    });
  }

  Future<void> _searchAndAddByName({String initialQuery = ''}) async {
    if (_busy) return;
    _busy = true;
    final repo = context.read<ProductRepository>();
    final messenger = ScaffoldMessenger.of(context);
    await _scanner.safePause();
    Product? picked;
    try {
      if (!mounted) return;
      picked = await showModalBottomSheet<Product>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        builder: (_) => _ProductNamePickerSheet(
          repo: repo,
          initialQuery: initialQuery,
        ),
      );
    } finally {
      _busy = false;
    }

    if (!mounted) return;
    if (picked != null) {
      if (picked.isWeighted) {
        await _promptWeightAndAdd(picked);
        return;
      }
      _cart.addUnitProduct(picked);
      ScanBeep.play();
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(milliseconds: 900),
          content: Text('${picked.name} sepete eklendi'),
        ),
      );
    }

    if (mounted && widget.isActive) {
      _lastScanAt = DateTime.now();
      _stabilizer.markResumed();
      await _scanner.safeStart();
    }
  }

  Future<void> _addBarcode(String rawCode) async {
    _busy = true;
    final repo = context.read<ProductRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final scale = ScaleBarcode.tryParse(rawCode);
    final lookupBarcode = scale?.productKey ?? rawCode;

    final product = await repo.getByBarcode(lookupBarcode);
    if (!mounted) {
      _busy = false;
      return;
    }

    if (product == null) {
      _busy = false;
      final isAdmin = isAdminRole(context, listen: false);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text('Ürün bulunamadı: $lookupBarcode'),
          action: isAdmin
              ? SnackBarAction(
                  label: 'Hızlı Ekle',
                  onPressed: () => _quickCreateAndAdd(rawCode),
                )
              : null,
        ),
      );
      return;
    }

    if (!product.isActive) {
      _busy = false;
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(content: Text('${product.name} pasif ürün, satışa eklenmedi.')),
      );
      return;
    }

    if (scale != null) {
      _busy = false;
      if (!product.isWeighted) {
        messenger.showSnackBar(
          SnackBar(content: Text('${product.name} kiloluk ürün olarak tanımlı değil.')),
        );
        return;
      }
      if (scale.weightGrams <= 0) {
        messenger.showSnackBar(const SnackBar(content: Text('Etikette geçerli ağırlık yok.')));
        return;
      }
      _cart.addWeightedProduct(product, scale.weightGrams);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(milliseconds: 900),
          content: Text(
            '${product.name} • ${ScaleBarcode.formatQuantity(scale.weightGrams, isWeighted: true)} eklendi',
          ),
        ),
      );
    } else if (product.isWeighted) {
      // Kiloluk ürünün ana barkodu elle okutulduysa gramaj sorulabilir.
      await _promptWeightAndAdd(product);
    } else {
      _busy = false;
      _cart.addUnitProduct(product);
    }
  }

  Future<void> _quickCreateAndAdd(String rawCode) async {
    _busy = true;
    final repo = context.read<ProductRepository>();
    final messenger = ScaffoldMessenger.of(context);
    await _scanner.safePause();
    try {
      if (!mounted) return;
      final created = await showProductEditSheet(
        context,
        initialBarcode: rawCode,
        onGenerateInternalBarcode: repo.nextInternalBarcode,
      );
      if (created == null) return;
      await repo.insert(created);
      if (!mounted) return;
      final scale = ScaleBarcode.tryParse(rawCode);
      if (scale != null && scale.weightGrams > 0) {
        _cart.addWeightedProduct(created, scale.weightGrams);
      } else if (created.isWeighted) {
        final grams = await showWeightedEntryDialog(context, product: created);
        if (grams != null && grams > 0) {
          _cart.addWeightedProduct(created, grams);
        }
      } else {
        _cart.addUnitProduct(created);
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Ürün eklenemedi: $e')));
    } finally {
      _busy = false;
      if (mounted && widget.isActive) {
        _lastScanAt = DateTime.now();
        _stabilizer.markResumed();
        await _scanner.safeStart();
      }
    }
  }

  Future<void> _promptWeightAndAdd(Product product) async {
    _busy = true;
    await _scanner.safePause();
    try {
      if (!mounted) return;
      final grams = await showWeightedEntryDialog(context, product: product);
      if (grams != null && grams > 0) {
        _cart.addWeightedProduct(product, grams);
      }
    } finally {
      _busy = false;
      if (mounted && widget.isActive) {
        _lastScanAt = DateTime.now();
        _stabilizer.markResumed();
        await _scanner.safeStart();
      }
    }
  }

  Future<void> _editCartLine(SaleCartLine line) async {
    if (_busy) return;
    _busy = true;
    await _scanner.safePause();
    try {
      if (!mounted) return;
      final res = await showCartLineEditDialog(context, line: line);
      if (res == null) return;
      if (res.delete) {
        _cart.removeLine(line.lineId);
      } else {
        _cart.updateLine(
          line.lineId,
          quantity: res.quantity,
          unitPriceKurus: res.unitPriceKurus,
          vatRate: res.vatRate,
        );
      }
    } finally {
      _busy = false;
      if (mounted && widget.isActive) {
        _lastScanAt = DateTime.now();
        _stabilizer.markResumed();
        await _scanner.safeStart();
      }
    }
  }

  Future<void> _checkout() async {
    if (_cart.isEmpty || _busy) return;
    _busy = true;
    final salesRepo = context.read<SaleRepository>();
    final sync = context.read<SupabaseSyncService>();
    final messenger = ScaffoldMessenger.of(context);
    await _scanner.safePause();
    try {
      if (!mounted) return;
      final res = await showSaleCheckoutDialog(context, cart: _cart);
      if (res == null) return;

      final (sale, items) = _cart.toRecords(
        paymentMethod: res.paymentMethod,
        finalTotalKurus: res.finalTotalKurus,
        cashAmountKurus: res.cashAmountKurus,
        cardAmountKurus: res.cardAmountKurus,
      );
      await salesRepo.recordSale(sale, items);
      _cart.clear();

      // Supabase yapılandırıldıysa stok düşüşünü arka planda hemen buluta gönder (kasayı bekletmeden).
      sync.tryAutoSync();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Satış tamamlandı: ${Money.format(sale.finalTotalKurus, withSymbol: true)} '
            '(${sale.paymentSummary})',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Satış kaydedilemedi: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      _busy = false;
      if (mounted && widget.isActive) {
        _lastScanAt = DateTime.now();
        _stabilizer.markResumed();
        await _scanner.safeStart();
      }
    }
  }

  void _holdCurrentCart() {
    if (_cart.isEmpty) return;
    final held = _cart.park();
    setState(() => _heldCarts.insert(0, held));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            'Sepet beklemeye alındı (${held.totalPackageCount} ürün, '
            '${Money.format(held.totalKurus, withSymbol: true)})',
          ),
        ),
      );
  }

  Future<void> _openHeldCartsSheet() async {
    if (_heldCarts.isEmpty) return;
    await _scanner.safePause();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final theme = Theme.of(ctx);
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Bekleyen Sepetler (${_heldCarts.length})', style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                if (_heldCarts.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('Bekleyen sepet yok.')),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _heldCarts.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final h = _heldCarts[i];
                        return ListTile(
                          title: Text(h.previewLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            '${DateFormat('HH:mm').format(h.heldAt)}  •  '
                            '${h.totalPackageCount} ürün  •  '
                            '${Money.format(h.totalKurus, withSymbol: true)}',
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FilledButton.tonal(
                                onPressed: () {
                                  setState(() {
                                    _heldCarts.removeAt(i);
                                    if (!_cart.isEmpty) {
                                      _heldCarts.insert(0, _cart.park());
                                    }
                                    _cart.restore(h);
                                  });
                                  Navigator.pop(ctx);
                                },
                                child: const Text('Geri Al'),
                              ),
                              IconButton(
                                tooltip: 'Sil',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () {
                                  setState(() => _heldCarts.removeAt(i));
                                  setSheetState(() {});
                                  if (_heldCarts.isEmpty) Navigator.pop(ctx);
                                },
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
    if (mounted && widget.isActive) {
      _lastScanAt = DateTime.now();
      _stabilizer.markResumed();
      await _scanner.safeStart();
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Satış'),
        actions: [
          if (_heldCarts.isNotEmpty)
            IconButton(
              tooltip: 'Bekleyen sepetler',
              icon: Badge(
                label: Text('${_heldCarts.length}'),
                child: const Icon(Icons.shopping_basket_outlined),
              ),
              onPressed: _openHeldCartsSheet,
            ),
          ListenableBuilder(
            listenable: _cart,
            builder: (_, _) => _cart.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: 'Sepeti beklet',
                    icon: const Icon(Icons.pause_circle_outline),
                    onPressed: _holdCurrentCart,
                  ),
          ),
          if (isCameraScannerSupported)
            IconButton(
              tooltip: 'Fener',
              icon: const Icon(Icons.flashlight_on_outlined),
              onPressed: () => _scanner.safeToggleTorch(),
            ),
          IconButton(
            tooltip: 'Satış & Gün Sonu Raporu',
            icon: const Icon(Icons.bar_chart),
            onPressed: () async {
              await _scanner.safePause();
              if (!context.mounted) return;
              await Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SalesReportScreen()),
              );
              if (mounted && widget.isActive) {
                _lastScanAt = DateTime.now();
                _stabilizer.markResumed();
                await _scanner.safeStart();
              }
            },
          ),
          ListenableBuilder(
            listenable: _cart,
            builder: (_, _) => _cart.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: 'Sepeti temizle',
                    icon: const Icon(Icons.delete_sweep_outlined),
                    onPressed: () => _cart.clear(),
                  ),
          ),
        ],
      ),
      body: wide
          ? Row(children: [
              Expanded(child: _buildScannerArea()),
              const VerticalDivider(width: 1),
              Expanded(child: _buildCartArea()),
            ])
          : Column(children: [
              Expanded(flex: 4, child: _buildScannerArea()),
              Expanded(flex: 5, child: _buildCartArea()),
            ]),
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
                'Kamera izni verilmedi. Barkodu aşağıdan elle veya Bluetooth okuyucuyla okutabilirsiniz.',
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _manualController,
                  focusNode: _manualFocus,
                  textInputAction: TextInputAction.done,
                  onSubmitted: _onManualSubmit,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Barkod okut veya ürün adı yaz',
                    prefixIcon: Icon(Icons.qr_code_scanner),
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                onPressed: _searchAndAddByName,
                icon: const Icon(Icons.search),
                label: const Text('İsimle Ekle'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCartArea() {
    return ListenableBuilder(
      listenable: _cart,
      builder: (context, _) {
        final theme = Theme.of(context);
        final lines = _cart.lines;
        return Column(
          children: [
            Expanded(
              child: lines.isEmpty
                  ? const Center(child: Text('Sepet boş. Ürün veya terazi etiketi okutun.'))
                  : ListView.separated(
                      itemCount: lines.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final l = lines[lines.length - 1 - i]; // en yeni üstte
                        return Dismissible(
                          key: ValueKey(l.lineId),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            color: theme.colorScheme.errorContainer,
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 16),
                            child: const Icon(Icons.delete_outline),
                          ),
                          onDismissed: (_) => _cart.removeLine(l.lineId),
                          child: ListTile(
                            dense: true,
                            onTap: () => _editCartLine(l),
                            title: Text(l.productName),
                            subtitle: Text(
                              '${ScaleBarcode.formatQuantity(l.quantity, isWeighted: l.isWeighted)} × '
                              '${Money.format(Money.addVat(l.unitPriceKurus, l.vatRate))}${l.isWeighted ? ' ₺/kg' : ' ₺'}',
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!l.isWeighted) ...[
                                  IconButton(
                                    icon: const Icon(Icons.remove_circle_outline, size: 20),
                                    onPressed: () => _cart.decrementUnit(l.lineId),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.add_circle_outline, size: 20),
                                    onPressed: () => _cart.incrementUnit(l.lineId),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ] else
                                  IconButton(
                                    tooltip: 'Satırı düzenle',
                                    icon: const Icon(Icons.edit_outlined, size: 18),
                                    onPressed: () => _editCartLine(l),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                Text(
                                  Money.format(l.lineTotalKurus, withSymbol: true),
                                  style: theme.textTheme.titleSmall,
                                ),
                              ],
                            ),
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
                              '${_cart.totalPackageCount} ürün • ${_cart.lineCount} kalem',
                              style: theme.textTheme.labelMedium,
                            ),
                            Text(
                              'Toplam: ${Money.format(_cart.subtotalKurus, withSymbol: true)}',
                              style: theme.textTheme.titleLarge,
                            ),
                          ],
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: lines.isEmpty || _busy ? null : _checkout,
                        icon: const Icon(Icons.point_of_sale),
                        label: const Text('Satışı Onayla'),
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

class _ProductNamePickerSheet extends StatefulWidget {
  const _ProductNamePickerSheet({
    required this.repo,
    this.initialQuery = '',
  });

  final ProductRepository repo;
  final String initialQuery;

  @override
  State<_ProductNamePickerSheet> createState() => _ProductNamePickerSheetState();
}

class _ProductNamePickerSheetState extends State<_ProductNamePickerSheet> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.initialQuery);
  List<ProductSearchResult> _results = const [];
  bool _loading = true;
  int _searchSeq = 0;

  @override
  void initState() {
    super.initState();
    _search(widget.initialQuery);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    final seq = ++_searchSeq;
    setState(() => _loading = true);
    final res = await widget.repo.listAll(query: q, includeInactive: false, limit: 50);
    if (!mounted || seq != _searchSeq) return;
    setState(() {
      _results = res;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final height = MediaQuery.sizeOf(context).height * 0.75;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _ctrl,
                autofocus: true,
                textInputAction: TextInputAction.search,
                onChanged: _search,
                decoration: InputDecoration(
                  hintText: 'Ürün adı veya barkod ara...',
                  prefixIcon: const Icon(Icons.search),
                  border: const OutlineInputBorder(),
                  suffixIcon: _ctrl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _ctrl.clear();
                            _search('');
                          },
                        ),
                ),
              ),
            ),
            if (_loading) const LinearProgressIndicator(),
            Expanded(
              child: !_loading && _results.isEmpty
                  ? const Center(child: Text('Eşleşen ürün bulunamadı.'))
                  : ListView.separated(
                      itemCount: _results.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final p = _results[i].product;
                        return ListTile(
                          title: Text(p.name),
                          subtitle: Text(
                            '${p.barcode}  •  Stok: ${ScaleBarcode.formatQuantity(p.currentStock, isWeighted: p.isWeighted)}'
                            '${p.vatRate > 0 ? '  •  KDV %${p.vatRate}' : ''}',
                          ),
                          trailing: Text(
                            '${Money.format(p.sellingPriceWithVatKurus, withSymbol: true)}'
                            '${p.isWeighted ? '/kg' : ''}',
                            style: theme.textTheme.titleSmall,
                          ),
                          onTap: () => Navigator.pop(context, p),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
