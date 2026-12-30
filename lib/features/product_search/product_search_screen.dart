import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/barcode_scanner_view.dart';
import '../../core/money.dart';
import '../../core/role_controller.dart';
import '../../core/scale_barcode.dart';
import '../../core/theme_controller.dart';
import '../../core/update_checker.dart';
import '../../data/app_database.dart';
import '../../data/product_repository.dart';
import '../../data/supabase_auth_service.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';
import '../auth/user_management_screen.dart';
import '../data_transfer/data_transfer_screen.dart';
import '../expenses/expenses_screen.dart';
import '../receipt/supplier_summary_screen.dart';
import 'bulk_price_update_screen.dart';
import 'expiry_alerts_screen.dart';
import 'product_edit_sheet.dart';
import 'stock_adjustments_screen.dart';

enum _StockFilter { all, outOfStock, lowStock }

class ProductSearchScreen extends StatefulWidget {
  const ProductSearchScreen({super.key, this.refreshTick = 0});

  /// Sekmeye her geçildiğinde artırılarak stok/son alış bilgisinin güncel kalmasını sağlar.
  final int refreshTick;

  @override
  State<ProductSearchScreen> createState() => _ProductSearchScreenState();
}

class _ProductSearchScreenState extends State<ProductSearchScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  List<ProductSearchResult> _results = [];
  String _query = '';
  bool _includeInactive = false;
  _StockFilter _stockFilter = _StockFilter.all;
  bool _loading = true;
  int _loadSeq = 0;

  static bool _isOutOfStock(Product p) => p.currentStock <= 0;
  static bool _isLowStock(Product p) => p.currentStock <= (p.isWeighted ? 1000 : 5);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ProductSearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTick != widget.refreshTick) {
      _load();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _load(value));
  }

  /// Bluetooth barkod okuyucu (HID) barkodu yazıp Enter gönderir:
  /// anında arama yapılır ve alan yeni okuma için seçili kalır.
  void _onSubmitted(String value) {
    _debounce?.cancel();
    _load(value);
    _focus.requestFocus();
    _controller.selection = TextSelection(baseOffset: 0, extentOffset: _controller.text.length);
  }

  Future<void> _load([String? value]) async {
    final seq = ++_loadSeq;
    final repo = context.read<ProductRepository>();
    final isAdmin = isAdminRole(context, listen: false);
    final q = (value ?? _controller.text).trim();
    setState(() => _loading = true);
    final res = await repo.listAll(
      query: q,
      includeInactive: isAdmin && _includeInactive,
    );
    if (!mounted || seq != _loadSeq) return;
    final filtered = switch (_stockFilter) {
      _StockFilter.all => res,
      _StockFilter.outOfStock => res.where((r) => _isOutOfStock(r.product)).toList()
        ..sort((a, b) => a.product.currentStock.compareTo(b.product.currentStock)),
      _StockFilter.lowStock => res.where((r) => _isLowStock(r.product)).toList()
        ..sort((a, b) => a.product.currentStock.compareTo(b.product.currentStock)),
    };
    setState(() {
      _query = q;
      _results = filtered;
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
    if (mounted) await _load();
  }

  Future<void> _scanBarcode() async {
    _focus.unfocus();
    final code = await scanSingleBarcode(context, title: 'Barkod ile Ürün Ara');
    if (code == null || !mounted) return;
    _debounce?.cancel();
    _controller.text = code;
    _controller.selection = TextSelection.collapsed(offset: code.length);
    await _load(code);
  }

  void _triggerAutoSync() {
    try {
      context.read<SupabaseSyncService>().tryAutoSync();
    } catch (_) {}
  }

  Future<void> _createProduct() async {
    final repo = context.read<ProductRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final created = await showProductEditSheet(
      context,
      initialBarcode: RegExp(r'^\d+$').hasMatch(_query) ? _query : null,
      onGenerateInternalBarcode: repo.nextInternalBarcode,
    );
    if (created == null) return;
    try {
      await repo.insert(created);
      _triggerAutoSync();
      if (mounted) await _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Ürün eklenemedi (barkod kayıtlı olabilir): $e')));
    }
  }

  Future<void> _editProduct(Product product) async {
    final repo = context.read<ProductRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final updated = await showProductEditSheet(
      context,
      product: product,
      onGenerateInternalBarcode: repo.nextInternalBarcode,
    );
    if (updated == null) return;
    try {
      await repo.update(updated, oldBarcode: product.barcode);
      _triggerAutoSync();
      if (mounted) await _load();
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Ürün güncellenemedi: $e')),
      );
    }
  }

  Future<void> _checkUpdateManually() async {
    final appDb = context.read<AppDatabase>();
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Güncelleme kontrol ediliyor...'),
        duration: Duration(seconds: 2),
      ),
    );
    final res = await UpdateChecker.checkForUpdate();
    if (!mounted) return;
    messenger.hideCurrentSnackBar();
    if (res.status == UpdateCheckStatus.available && res.update != null) {
      await showUpdateDialog(
        context,
        info: res.update!,
        currentVersion: res.currentVersion,
        appDb: appDb,
        allowSkip: false,
      );
    } else if (res.status == UpdateCheckStatus.upToDate) {
      messenger.showSnackBar(
        SnackBar(content: Text('Uygulama güncel (v${res.currentVersion}).')),
      );
    } else {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Güncelleme kontrol edilemedi. İnternet bağlantınızı kontrol edin.'),
        ),
      );
    }
  }

  Future<void> _showAccountDialog() async {
    SupabaseAuthService? auth;
    SupabaseSyncService? sync;
    try {
      auth = context.read<SupabaseAuthService>();
      sync = context.read<SupabaseSyncService>();
    } catch (_) {}
    final session = auth?.session;
    if (session == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Çevrim dışı modda çalışıyorsunuz.')),
      );
      return;
    }

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(
              session.role.isAdminOrAbove
                  ? Icons.admin_panel_settings
                  : Icons.person_outline,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(session.username)),
          ],
        ),
        content: Text('Rol: ${session.role.label}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Kapat'),
          ),
          if (session.role.isAdminOrAbove)
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(ctx, 'users'),
              icon: const Icon(Icons.manage_accounts_outlined),
              label: const Text('Kullanıcılar'),
            ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, 'logout'),
            icon: const Icon(Icons.logout),
            label: const Text('Çıkış Yap'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'users') {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const UserManagementScreen()),
      );
    } else if (action == 'logout' && auth != null && sync != null) {
      final cfg = await sync.loadConfig();
      await auth.signOut(cfg);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = isAdminRole(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(isAdmin ? 'Ürün Arama (Admin)' : 'Ürün Arama'),
        actions: [
          ValueListenableBuilder<UpdateCheckResult?>(
            valueListenable: UpdateChecker.availableUpdate,
            builder: (context, res, _) {
              final info = res?.update;
              if (res?.status != UpdateCheckStatus.available || info == null) {
                return const SizedBox.shrink();
              }
              final wide = MediaQuery.sizeOf(context).width >= 600;
              if (wide) {
                return Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: FilledButton.tonalIcon(
                    onPressed: () => startAppUpdate(
                      context,
                      info: info,
                      appDb: context.read<AppDatabase>(),
                    ),
                    icon: const Icon(Icons.system_update, size: 18),
                    label: Text('Güncelle ${info.tagName}'),
                  ),
                );
              }
              return IconButton(
                tooltip: 'Tek tıkla güncelle (${info.tagName})',
                icon: Badge(
                  child: Icon(
                    Icons.system_update,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                onPressed: () => startAppUpdate(
                  context,
                  info: info,
                  appDb: context.read<AppDatabase>(),
                ),
              );
            },
          ),
          IconButton(
            tooltip: 'Hesap & Oturum',
            icon: Icon(
              isAdmin ? Icons.admin_panel_settings : Icons.person_outline,
              color: isAdmin ? Theme.of(context).colorScheme.primary : null,
            ),
            onPressed: _showAccountDialog,
          ),
          PopupMenuButton<ThemeMode>(
            tooltip: 'Tema',
            icon: Icon(
              switch (context.watch<ThemeController>().mode) {
                ThemeMode.dark => Icons.dark_mode,
                ThemeMode.light => Icons.light_mode,
                ThemeMode.system => Icons.brightness_auto,
              },
            ),
            onSelected: (m) => context.read<ThemeController>().setMode(m),
            itemBuilder: (_) => const [
              PopupMenuItem(value: ThemeMode.system, child: Text('Sistem teması')),
              PopupMenuItem(value: ThemeMode.light, child: Text('Açık tema')),
              PopupMenuItem(value: ThemeMode.dark, child: Text('Karanlık tema')),
            ],
          ),
          PopupMenuButton<String>(
            tooltip: 'Araçlar',
            icon: const Icon(Icons.more_vert),
            onSelected: (action) async {
              if (action == 'update') {
                await _checkUpdateManually();
                return;
              }
              if (action == 'account') {
                await _showAccountDialog();
                return;
              }
              Widget? page;
              switch (action) {
                case 'users':
                  page = const UserManagementScreen();
                case 'adjustments':
                  page = const StockAdjustmentsScreen();
                case 'expiry':
                  page = const ExpiryAlertsScreen();
                case 'bulk_price':
                  page = const BulkPriceUpdateScreen();
                case 'suppliers':
                  page = const SupplierSummaryScreen();
                case 'expenses':
                  page = const ExpensesScreen();
                case 'transfer':
                  page = const DataTransferScreen();
              }
              if (page != null) {
                await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page!));
                if (mounted) await _load();
              }
            },
            itemBuilder: (_) => [
              if (isAdmin) ...const [
                PopupMenuItem(
                  value: 'adjustments',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.fact_check_outlined),
                    title: Text('Stok Düzeltme Geçmişi'),
                  ),
                ),
                PopupMenuItem(
                  value: 'expiry',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.event_available_outlined),
                    title: Text('SKT Takibi & Uyarılar'),
                  ),
                ),
                PopupMenuItem(
                  value: 'bulk_price',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.price_change_outlined),
                    title: Text('Toplu Fiyat Güncelle'),
                  ),
                ),
                PopupMenuItem(
                  value: 'suppliers',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.storefront_outlined),
                    title: Text('Tedarikçi Özeti'),
                  ),
                ),
                PopupMenuItem(
                  value: 'expenses',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.account_balance_wallet_outlined),
                    title: Text('Giderler & Masraflar'),
                  ),
                ),
                PopupMenuItem(
                  value: 'users',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.manage_accounts_outlined),
                    title: Text('Kullanıcılar & Roller'),
                  ),
                ),
                PopupMenuDivider(),
                PopupMenuItem(
                  value: 'transfer',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.import_export),
                    title: Text('Veri Aktarımı & Yedekle'),
                  ),
                ),
              ],
              const PopupMenuItem(
                value: 'update',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.system_update_outlined),
                  title: Text('Güncelleme Kontrol Et'),
                ),
              ),
              const PopupMenuItem(
                value: 'account',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.person_outline),
                  title: Text('Hesap / Çıkış Yap'),
                ),
              ),
            ],
          ),
          if (kDebugMode && isAdmin)
            IconButton(
              tooltip: 'Örnek ürün ekle (debug)',
              icon: const Icon(Icons.playlist_add),
              onPressed: _addSample,
            ),
        ],
      ),
      floatingActionButton: isAdmin
          ? FloatingActionButton.extended(
              onPressed: _createProduct,
              icon: const Icon(Icons.add),
              label: const Text('Yeni Ürün'),
            )
          : null,
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                child: TextField(
                  controller: _controller,
                  focusNode: _focus,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onChanged: _onChanged,
                  onSubmitted: _onSubmitted,
                  decoration: InputDecoration(
                    hintText: 'Ürün adı veya barkod',
                    prefixIcon: IconButton(
                      tooltip: isCameraScannerSupported
                          ? 'Kamera ile barkod okut'
                          : 'Barkod okut / gir',
                      icon: const Icon(Icons.qr_code_scanner),
                      onPressed: _scanBarcode,
                    ),
                    border: const OutlineInputBorder(),
                    suffixIcon: _controller.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _controller.clear();
                              _load('');
                              _focus.requestFocus();
                            },
                          ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                child: Row(
                  children: [
                    Text(
                      '${_results.length} ürün',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ChoiceChip(
                              label: const Text('Tümü'),
                              selected: _stockFilter == _StockFilter.all,
                              onSelected: (_) {
                                setState(() => _stockFilter = _StockFilter.all);
                                _load();
                              },
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: const Text('Bitenler'),
                              selected: _stockFilter == _StockFilter.outOfStock,
                              onSelected: (_) {
                                setState(() => _stockFilter = _StockFilter.outOfStock);
                                _load();
                              },
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: const Text('Azalanlar'),
                              selected: _stockFilter == _StockFilter.lowStock,
                              onSelected: (_) {
                                setState(() => _stockFilter = _StockFilter.lowStock);
                                _load();
                              },
                            ),
                            if (isAdmin) ...[
                              const SizedBox(width: 6),
                              FilterChip(
                                label: const Text('Pasifler'),
                                selected: _includeInactive,
                                onSelected: (v) {
                                  setState(() => _includeInactive = v);
                                  _load();
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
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

  Future<void> _refreshWithSync() async {
    SupabaseSyncService? sync;
    try {
      sync = context.read<SupabaseSyncService>();
    } catch (_) {}
    if (sync != null) {
      await sync.trySyncOnRefresh();
    }
    if (mounted) await _load();
  }

  Widget _buildResults() {
    final isAdmin = isAdminRole(context);
    if (!_loading && _results.isEmpty) {
      final emptyMsg = _query.isEmpty
          ? (isAdmin
              ? 'Henüz kayıtlı ürün yok. "Yeni Ürün" ile ekleyebilirsiniz.'
              : 'Henüz kayıtlı ürün yok.')
          : '"$_query" için ürün bulunamadı.';
      return RefreshIndicator(
        onRefresh: _refreshWithSync,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: 300,
              child: Center(child: Text(emptyMsg, textAlign: TextAlign.center)),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refreshWithSync,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 88),
        itemCount: _results.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) => _ProductCard(
          result: _results[i],
          isAdmin: isAdmin,
          onTap: isAdmin ? () => _editProduct(_results[i].product) : null,
          onAdjustStock: isAdmin
              ? () async {
                  final changed = await showStockAdjustDialog(context, _results[i].product);
                  if (changed == true && mounted) await _load();
                }
              : null,
        ),
      ),
    );
  }
}

class _ProductCard extends StatelessWidget {
  const _ProductCard({
    required this.result,
    required this.isAdmin,
    this.onTap,
    this.onAdjustStock,
  });
  final ProductSearchResult result;
  final bool isAdmin;
  final VoidCallback? onTap;
  final VoidCallback? onAdjustStock;

  @override
  Widget build(BuildContext context) {
    final p = result.product;
    final last = result.lastPurchase;
    final theme = Theme.of(context);
    final costWithVat =
        p.purchasePriceKurus > 0 ? p.purchasePriceWithVatKurus : (last?.unitPriceKurus ?? 0);
    final sellWithVat = p.sellingPriceWithVatKurus;
    final profitPct = Money.profitPercent(costWithVat, sellWithVat);
    final profitKurus = sellWithVat - costWithVat;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(p.name, style: theme.textTheme.titleMedium),
                        Text(
                          '${p.barcode}  •  KDV %${p.vatRate}'
                          '${p.isWeighted ? '  •  Kiloluk' : ''}'
                          '${p.packSize == null ? '' : '  •  Koli: ${p.packSize}'}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (!p.isActive)
                    Chip(
                      label: const Text('Pasif'),
                      visualDensity: VisualDensity.compact,
                      backgroundColor: theme.colorScheme.surfaceContainerHighest,
                    ),
                  if (isAdmin) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Stok düzelt / sayım',
                      icon: const Icon(Icons.tune, size: 18),
                      visualDensity: VisualDensity.compact,
                      onPressed: onAdjustStock,
                    ),
                    const Icon(Icons.edit_outlined, size: 18),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  _Info(
                    label: p.isWeighted ? 'Satış (KDV dahil/kg)' : 'Satış (KDV dahil)',
                    value: '${Money.format(p.sellingPriceWithVatKurus, withSymbol: true)}'
                        '${p.isWeighted ? '/kg' : ''}',
                  ),
                  if (isAdmin)
                    _Info(
                      label: 'Satış (KDV hariç)',
                      value: '${Money.format(p.sellingPriceKurus, withSymbol: true)}'
                          '${p.isWeighted ? '/kg' : ''}',
                    ),
                  _Info(
                    label: 'Mevcut stok',
                    value: ScaleBarcode.formatQuantity(p.currentStock, isWeighted: p.isWeighted),
                    valueColor: p.currentStock <= 0
                        ? theme.colorScheme.error
                        : (p.currentStock <= (p.isWeighted ? 1000 : 5)
                            ? theme.colorScheme.tertiary
                            : null),
                  ),
                ],
              ),
              if (isAdmin) ...[
                const Divider(height: 20),
                if (last == null)
                  Text(
                    p.purchasePriceKurus > 0
                        ? 'Alış (KDV hariç): ${Money.format(p.purchasePriceKurus, withSymbol: true)}'
                            '${p.isWeighted ? '/kg' : ''}  •  KDV dahil: '
                            '${Money.format(p.purchasePriceWithVatKurus, withSymbol: true)}'
                            '${p.isWeighted ? '/kg' : ''}'
                        : 'Henüz alış kaydı yok',
                    style: theme.textTheme.bodyMedium,
                  )
                else
                  Row(
                    children: [
                      _Info(label: 'Son alış tarihi', value: DateFormat('dd.MM.yyyy').format(last.date)),
                      _Info(
                        label: p.isWeighted ? 'Son alış (kg)' : 'Son alış adedi',
                        value: ScaleBarcode.formatQuantity(last.quantity, isWeighted: p.isWeighted),
                      ),
                      _Info(
                        label: p.isWeighted ? 'Kg alış' : 'Birim alış',
                        value: '${Money.format(last.unitPriceKurus, withSymbol: true)}'
                            '${p.isWeighted ? '/kg' : ''}',
                      ),
                    ],
                  ),
                if (profitPct != null) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(
                      profitKurus >= 0 ? Icons.trending_up : Icons.trending_down,
                      size: 16,
                      color: profitKurus >= 0 ? Colors.green : theme.colorScheme.error,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Kâr: ${profitKurus > 0 ? '+' : ''}${Money.format(profitKurus, withSymbol: true)}'
                      '${p.isWeighted ? '/kg' : ''}  (${Money.formatProfitPercent(profitPct)})',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: profitKurus >= 0 ? Colors.green : theme.colorScheme.error,
                      ),
                    ),
                  ],
                ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Info extends StatelessWidget {
  const _Info({required this.label, required this.value, this.valueColor});
  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.labelSmall),
          Text(value, style: theme.textTheme.titleSmall?.copyWith(color: valueColor)),
        ],
      ),
    );
  }
}
