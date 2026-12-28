import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../core/receipt_photo_helper.dart';
import '../../core/role_controller.dart';
import '../../core/scale_barcode.dart';
import '../../core/trusted_clock.dart';
import '../../data/receipt_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';
import 'supplier_summary_screen.dart';

enum _DocFilter { all, receipt, invoice }

const _monthNamesTr = [
  'Ocak',
  'Şubat',
  'Mart',
  'Nisan',
  'Mayıs',
  'Haziran',
  'Temmuz',
  'Ağustos',
  'Eylül',
  'Ekim',
  'Kasım',
  'Aralık',
];

String _formatMonthLabel(({int year, int month}) ym) =>
    '${_monthNamesTr[ym.month - 1]} ${ym.year}';

class ReceiptHistoryScreen extends StatefulWidget {
  const ReceiptHistoryScreen({super.key, this.refreshTick = 0});

  /// Sekmeye her geçildiğinde artırılarak listenin güncel kalmasını sağlar.
  final int refreshTick;

  @override
  State<ReceiptHistoryScreen> createState() => _ReceiptHistoryScreenState();
}

class _ReceiptHistoryScreenState extends State<ReceiptHistoryScreen> {
  final _search = TextEditingController();
  Timer? _debounce;
  _DocFilter _filter = _DocFilter.all;
  late ({int year, int month})? _selectedMonth = () {
    final now = TrustedClock.now();
    return (year: now.year, month: now.month);
  }();
  List<({int year, int month})> _months = const [];
  List<ReceiptSummary> _items = [];
  InvoiceVatSummary? _invoiceVat;
  bool _loading = true;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ReceiptHistoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTick != widget.refreshTick) {
      _load();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _load);
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    final repo = context.read<ReceiptRepository>();
    setState(() => _loading = true);
    final docType = switch (_filter) {
      _DocFilter.all => null,
      _DocFilter.receipt => ReceiptType.receipt,
      _DocFilter.invoice => ReceiptType.invoice,
    };
    final now = TrustedClock.now();
    final currentYm = (year: now.year, month: now.month);
    final dbMonths = await repo.listAvailableMonths();
    final months = <({int year, int month})>{currentYm, ...dbMonths}.toList()
      ..sort((a, b) {
        final y = b.year.compareTo(a.year);
        return y != 0 ? y : b.month.compareTo(a.month);
      });

    final sel = _selectedMonth;
    final items = await repo.listReceipts(
      query: _search.text,
      docType: docType,
      year: sel?.year,
      month: sel?.month,
    );
    final vatSummary = await repo.getInvoiceVatSummary(
      year: sel?.year,
      month: sel?.month,
    );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _months = months;
      _items = items;
      _invoiceVat = vatSummary;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final inv = _invoiceVat;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Fiş / Fatura'),
        actions: [
          IconButton(
            tooltip: 'Tedarikçi Özeti',
            icon: const Icon(Icons.storefront_outlined),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SupplierSummaryScreen()),
              );
            },
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                child: TextField(
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  onChanged: _onSearchChanged,
                  onSubmitted: (_) => _load(),
                  decoration: InputDecoration(
                    hintText: 'Tedarikçi veya fiş/fatura no ara',
                    prefixIcon: const Icon(Icons.search),
                    border: const OutlineInputBorder(),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _search.clear();
                              _load();
                            },
                          ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: SegmentedButton<_DocFilter>(
                  segments: const [
                    ButtonSegment(value: _DocFilter.all, label: Text('Tümü')),
                    ButtonSegment(value: _DocFilter.receipt, label: Text('Fişler')),
                    ButtonSegment(value: _DocFilter.invoice, label: Text('Faturalar')),
                  ],
                  selected: {_filter},
                  onSelectionChanged: (s) {
                    setState(() => _filter = s.first);
                    _load();
                  },
                ),
              ),
              if (_months.isNotEmpty)
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: const Text('Tümü'),
                          selected: _selectedMonth == null,
                          onSelected: (_) {
                            setState(() => _selectedMonth = null);
                            _load();
                          },
                        ),
                      ),
                      for (final ym in _months)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(_formatMonthLabel(ym)),
                            selected: _selectedMonth == ym,
                            onSelected: (_) {
                              setState(() => _selectedMonth = ym);
                              _load();
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              if (inv != null && inv.invoiceCount > 0 && _filter != _DocFilter.receipt)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: _InvoiceVatCard(
                    summary: inv,
                    periodLabel: _selectedMonth == null ? 'Tümü' : _formatMonthLabel(_selectedMonth!),
                  ),
                ),
              if (_items.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                  child: Row(
                    children: [
                      Text(
                        '${_items.length} belge',
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                      const Spacer(),
                      Text(
                        'Dönem toplamı: ${Money.format(_items.fold(0, (s, e) => s + e.receipt.totalAmountKurus), withSymbol: true)}',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ],
                  ),
                ),
              if (_loading) const LinearProgressIndicator(),
              Expanded(child: _buildBody()),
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

  Widget _buildBody() {
    if (!_loading && _items.isEmpty) {
      final hasQuery = _search.text.trim().isNotEmpty;
      final emptyMsg = switch (_filter) {
        _DocFilter.receipt => 'Henüz kaydedilmiş fiş yok.',
        _DocFilter.invoice => 'Henüz kaydedilmiş fatura yok.',
        _DocFilter.all => 'Henüz kaydedilmiş fiş veya fatura yok.',
      };
      return RefreshIndicator(
        onRefresh: _refreshWithSync,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: 280,
              child: Center(
                child: Text(
                  hasQuery ? '"${_search.text.trim()}" için kayıt bulunamadı.' : emptyMsg,
                  textAlign: TextAlign.center,
                ),
              ),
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
        itemCount: _items.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final summary = _items[i];
          return _ReceiptCard(
            summary: summary,
            onTap: () async {
              final changed = await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => ReceiptDetailScreen(summary: summary),
                ),
              );
              if (changed == true && mounted) {
                await _load();
              }
            },
          );
        },
      ),
    );
  }
}

class _InvoiceVatCard extends StatelessWidget {
  const _InvoiceVatCard({required this.summary, required this.periodLabel});
  final InvoiceVatSummary summary;
  final String periodLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rates = summary.vatByRate.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    return Card(
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Faturalar Toplam KDV • $periodLabel (${summary.invoiceCount} fatura)',
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                Text(
                  Money.format(summary.totalVatKurus, withSymbol: true),
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'KDV hariç: ${Money.format(summary.totalNetKurus, withSymbol: true)}  •  '
              'KDV dahil: ${Money.format(summary.totalGrossKurus, withSymbol: true)}'
              '${rates.isEmpty ? '' : '  •  ${rates.map((e) => '%${e.key}: ${Money.format(e.value, withSymbol: true)}').join(', ')}'}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _ReceiptCard extends StatelessWidget {
  const _ReceiptCard({required this.summary, required this.onTap});
  final ReceiptSummary summary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final r = summary.receipt;
    final theme = Theme.of(context);
    final diff = summary.differenceKurus;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: r.isInvoice
                                ? theme.colorScheme.primaryContainer
                                : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            r.docType.label,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: r.isInvoice
                                  ? theme.colorScheme.onPrimaryContainer
                                  : theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            r.supplierName,
                            style: theme.textTheme.titleMedium,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${DateFormat('dd.MM.yyyy').format(r.receiptDate)}'
                      '${r.receiptNo == null ? '' : '  •  No: ${r.receiptNo}'}'
                      '${r.hasPhoto ? '  •  📷' : ''}',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${summary.lineCount} kalem  •  ${summary.formattedQuantitySummary}'
                      '${r.isInvoice ? '  •  KDV: ${Money.format(summary.totalVatKurus, withSymbol: true)}' : ''}',
                      style: theme.textTheme.labelMedium,
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    Money.format(r.totalAmountKurus, withSymbol: true),
                    style: theme.textTheme.titleMedium,
                  ),
                  if (diff != 0)
                    Text(
                      'Fark: ${diff > 0 ? '+' : ''}${Money.format(diff, withSymbol: true)}',
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.error),
                    ),
                ],
              ),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}

class ReceiptDetailScreen extends StatefulWidget {
  const ReceiptDetailScreen({super.key, required this.summary});
  final ReceiptSummary summary;

  @override
  State<ReceiptDetailScreen> createState() => _ReceiptDetailScreenState();
}

class _ReceiptDetailScreenState extends State<ReceiptDetailScreen> {
  late ReceiptSummary _summary = widget.summary;
  late Future<List<ReceiptEntryDetail>> _future;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _future = context.read<ReceiptRepository>().getEntries(_summary.receipt.id);
  }

  void _triggerAutoSync() {
    try {
      context.read<SupabaseSyncService>().tryAutoSync();
    } catch (_) {}
  }

  Future<void> _reload() async {
    final repo = context.read<ReceiptRepository>();
    final updated = await repo.getSummaryById(_summary.receipt.id);
    if (!mounted) return;
    setState(() {
      if (updated != null) _summary = updated;
      _future = repo.getEntries(_summary.receipt.id);
    });
  }

  bool _hasLocalPhoto(Receipt r) {
    final p = r.photoLocalPath;
    return p != null && p.isNotEmpty && File(p).existsSync();
  }

  bool _hasRemotePhoto(Receipt r) => r.photoUrl != null && r.photoUrl!.isNotEmpty;

  bool _hasViewablePhoto(Receipt r) => _hasLocalPhoto(r) || _hasRemotePhoto(r);

  Future<void> _pickOrUpdatePhoto() async {
    final repo = context.read<ReceiptRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final saved = await ReceiptPhotoHelper.pickAndSave(context, _summary.receipt.id);
    if (saved == null || !mounted) return;
    await repo.updateReceiptPhoto(_summary.receipt.id, saved);
    _changed = true;
    await _reload();
    _triggerAutoSync();
    messenger.showSnackBar(const SnackBar(content: Text('Belge fotoğrafı kaydedildi.')));
  }

  Future<void> _removePhoto() async {
    final r = _summary.receipt;
    final repo = context.read<ReceiptRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Fotoğraf kaldırılsın mı?'),
        content: const Text('Bu belgeye ekli fotoğraf kaldırılacak.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Vazgeç')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Kaldır')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final localPath = r.photoLocalPath;
    if (localPath != null && localPath.isNotEmpty) {
      final f = File(localPath);
      if (f.existsSync()) {
        await FileImage(f).evict();
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    await repo.updateReceiptPhoto(r.id, null);
    _changed = true;
    await _reload();
    _triggerAutoSync();
    messenger.showSnackBar(const SnackBar(content: Text('Belge fotoğrafı kaldırıldı.')));
  }

  Future<void> _openPhotoActions() async {
    final r = _summary.receipt;
    if (!r.hasPhoto) {
      await _pickOrUpdatePhoto();
      return;
    }
    final viewable = _hasViewablePhoto(r);
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (viewable)
              ListTile(
                leading: const Icon(Icons.visibility_outlined),
                title: const Text('Fotoğrafı görüntüle'),
                onTap: () => Navigator.pop(ctx, 'view'),
              ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Fotoğrafı değiştir'),
              onTap: () => Navigator.pop(ctx, 'replace'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: Theme.of(ctx).colorScheme.error),
              title: Text(
                'Fotoğrafı kaldır',
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
              onTap: () => Navigator.pop(ctx, 'remove'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'view') {
      ReceiptPhotoHelper.showViewer(
        context,
        localPath: r.photoLocalPath,
        remoteUrl: r.photoUrl,
        title: '${r.docType.label}: ${r.supplierName}',
      );
    } else if (action == 'replace') {
      await _pickOrUpdatePhoto();
    } else if (action == 'remove') {
      await _removePhoto();
    }
  }

  Future<void> _editHeader() async {
    final r = _summary.receipt;
    final repo = context.read<ReceiptRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final supplierCtrl = TextEditingController(text: r.supplierName);
    final noCtrl = TextEditingController(text: r.receiptNo ?? '');
    final totalCtrl = TextEditingController(text: Money.format(r.totalAmountKurus));
    var date = r.receiptDate;
    var docType = r.docType;

    final saved = await showDialog<Receipt>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Belge Bilgilerini Düzenle'),
          content: SingleChildScrollView(
            child: SizedBox(
              width: 400,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<ReceiptType>(
                    segments: const [
                      ButtonSegment(value: ReceiptType.receipt, label: Text('Fiş (KDV\'siz)')),
                      ButtonSegment(value: ReceiptType.invoice, label: Text('Fatura (KDV\'li)')),
                    ],
                    selected: {docType},
                    onSelectionChanged: (s) => setDialogState(() => docType = s.first),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: supplierCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Tedarikçi *',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  InkWell(
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: date,
                        firstDate: DateTime(2000),
                        lastDate: TrustedClock.now().add(const Duration(days: 365)),
                      );
                      if (picked != null) setDialogState(() => date = picked);
                    },
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Tarih',
                        border: OutlineInputBorder(),
                      ),
                      child: Text(DateFormat('dd.MM.yyyy').format(date)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Belge no (opsiyonel)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: totalCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                    decoration: const InputDecoration(
                      labelText: 'Dip toplam (₺)',
                      suffixText: '₺',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç')),
            FilledButton(
              onPressed: () {
                final sup = supplierCtrl.text.trim();
                final total = Money.parseToKurus(totalCtrl.text);
                if (sup.isEmpty || total == null || total < 0) return;
                final no = noCtrl.text.trim();
                Navigator.pop(
                  ctx,
                  Receipt(
                    id: r.id,
                    supplierName: sup,
                    receiptNo: no.isEmpty ? null : no,
                    receiptDate: date,
                    totalAmountKurus: total,
                    docType: docType,
                  ),
                );
              },
              child: const Text('Kaydet'),
            ),
          ],
        ),
      ),
    );
    supplierCtrl.dispose();
    noCtrl.dispose();
    totalCtrl.dispose();

    if (saved == null || !mounted) return;
    await repo.updateReceiptHeader(saved);
    _changed = true;
    _triggerAutoSync();
    await _reload();
    messenger.showSnackBar(const SnackBar(content: Text('Belge bilgileri güncellendi.')));
  }

  Future<void> _editEntry(ReceiptEntryDetail item) async {
    final e = item.entry;
    final r = _summary.receipt;
    final repo = context.read<ReceiptRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final qtyCtrl = TextEditingController(
      text: ScaleBarcode.formatQuantity(e.quantity, isWeighted: item.isWeighted, withUnit: false),
    );
    final priceCtrl = TextEditingController(text: Money.format(e.unitPurchasePriceKurus));
    var vatRate = r.isInvoice ? e.vatRate : 0;
    var expiryDate = e.expiryDate;

    final updated = await showDialog<StockEntry>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final parsedQty = item.isWeighted
              ? ScaleBarcode.parseKgToGrams(qtyCtrl.text)
              : int.tryParse(qtyCtrl.text.trim());
          final delta = parsedQty == null ? null : parsedQty - e.quantity;
          return AlertDialog(
            title: Text(item.productName),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 400,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: qtyCtrl,
                      autofocus: true,
                      keyboardType: item.isWeighted
                          ? const TextInputType.numberWithOptions(decimal: true)
                          : TextInputType.number,
                      inputFormatters: [
                        item.isWeighted
                            ? FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))
                            : FilteringTextInputFormatter.digitsOnly,
                      ],
                      onChanged: (_) => setDialogState(() {}),
                      decoration: InputDecoration(
                        labelText: item.isWeighted ? 'Ağırlık (kg)' : 'Adet',
                        suffixText: item.isWeighted ? 'kg' : 'ad.',
                        border: const OutlineInputBorder(),
                        helperText: delta != null && delta != 0
                            ? 'Stok farkı: ${delta > 0 ? '+' : ''}'
                                '${ScaleBarcode.formatQuantity(delta, isWeighted: item.isWeighted)}'
                            : null,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: priceCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                      decoration: InputDecoration(
                        labelText: item.isWeighted
                            ? 'Kg alış fiyatı (KDV dahil)'
                            : 'Birim alış fiyatı (KDV dahil)',
                        suffixText: item.isWeighted ? '₺/kg' : '₺',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    if (r.isInvoice) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final rate in Product.supportedVatRates)
                            ChoiceChip(
                              label: Text('%$rate'),
                              selected: vatRate == rate,
                              onSelected: (_) => setDialogState(() => vatRate = rate),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            onTap: () async {
                              final now = TrustedClock.now();
                              final picked = await showDatePicker(
                                context: ctx,
                                initialDate:
                                    expiryDate ?? DateTime(now.year, now.month + 6, now.day),
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2100),
                                helpText: 'Son Kullanma Tarihi (SKT)',
                              );
                              if (picked != null) {
                                setDialogState(
                                  () => expiryDate = DateTime(picked.year, picked.month, picked.day),
                                );
                              }
                            },
                            child: InputDecorator(
                              decoration: const InputDecoration(
                                labelText: 'SKT (opsiyonel)',
                                prefixIcon: Icon(Icons.event_available_outlined),
                                border: OutlineInputBorder(),
                              ),
                              child: Text(
                                expiryDate == null
                                    ? 'Belirtilmedi'
                                    : DateFormat('dd.MM.yyyy').format(expiryDate!),
                              ),
                            ),
                          ),
                        ),
                        if (expiryDate != null)
                          IconButton(
                            tooltip: 'SKT kaldır',
                            icon: const Icon(Icons.clear),
                            onPressed: () => setDialogState(() => expiryDate = null),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç')),
              FilledButton(
                onPressed: () {
                  final q = item.isWeighted
                      ? ScaleBarcode.parseKgToGrams(qtyCtrl.text)
                      : int.tryParse(qtyCtrl.text.trim());
                  final p = Money.parseToKurus(priceCtrl.text);
                  if (q == null || q <= 0 || p == null || p < 0) return;
                  Navigator.pop(
                    ctx,
                    StockEntry(
                      id: e.id,
                      receiptId: e.receiptId,
                      barcode: e.barcode,
                      quantity: q,
                      unitPurchasePriceKurus: p,
                      vatRate: r.isInvoice ? vatRate : 0,
                      expiryDate: expiryDate,
                    ),
                  );
                },
                child: const Text('Düzelt'),
              ),
            ],
          );
        },
      ),
    );
    qtyCtrl.dispose();
    priceCtrl.dispose();

    if (updated == null || !mounted) return;
    await repo.updateEntry(updated);
    _changed = true;
    _triggerAutoSync();
    await _reload();
    messenger.showSnackBar(const SnackBar(content: Text('Satır ve stok güncellendi.')));
  }

  Future<void> _deleteReceipt() async {
    final r = _summary.receipt;
    final repo = context.read<ReceiptRepository>();
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${r.docType.label} silinsin mi?'),
        content: Text(
          '"${r.supplierName}" (${DateFormat('dd.MM.yyyy').format(r.receiptDate)}) '
          'belgesi silinecek ve içindeki tüm ürünlerin stokları otomatik olarak geri düşülecek.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sil ve Stokları Düş'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    final deleted = await repo.deleteReceipt(r.id);
    if (deleted) {
      _triggerAutoSync();
      messenger.showSnackBar(
        SnackBar(content: Text('${r.docType.label} silindi, stoklar geri düşüldü.')),
      );
      navigator.pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    final r = summary.receipt;
    final theme = Theme.of(context);
    final diff = summary.differenceKurus;
    final isAdmin = isAdminRole(context);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('${r.docType.label}: ${r.supplierName}'),
          actions: [
            IconButton(
              tooltip: r.hasPhoto ? 'Fotoğraf seçenekleri' : 'Belge fotoğrafı ekle',
              icon: Icon(r.hasPhoto ? Icons.photo_library_outlined : Icons.add_a_photo_outlined),
              onPressed: _openPhotoActions,
            ),
            IconButton(
              tooltip: 'Belge bilgilerini düzenle',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _editHeader,
            ),
            if (isAdmin)
              IconButton(
                tooltip: '${r.docType.label} sil',
                icon: Icon(Icons.delete_outline, color: theme.colorScheme.error),
                onPressed: _deleteReceipt,
              ),
          ],
        ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Material(
                color: theme.colorScheme.surfaceContainerLow,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Belge: ${r.docType.label}  •  Tarih: ${DateFormat('dd.MM.yyyy').format(r.receiptDate)}'
                              '${r.receiptNo == null ? '' : '  •  No: ${r.receiptNo}'}',
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${summary.lineCount} kalem  •  ${summary.formattedQuantitySummary}'
                              '${r.isInvoice ? '' : '  •  KDV\'siz'}',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      if (_hasViewablePhoto(r)) ...[
                        const SizedBox(width: 8),
                        InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => ReceiptPhotoHelper.showViewer(
                            context,
                            localPath: r.photoLocalPath,
                            remoteUrl: r.photoUrl,
                            title: '${r.docType.label}: ${r.supplierName}',
                          ),
                          child: _buildPhotoThumb(r, theme),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: FutureBuilder<List<ReceiptEntryDetail>>(
                  future: _future,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snapshot.hasError) {
                      return Center(child: Text('Satırlar yüklenemedi: ${snapshot.error}'));
                    }
                    final entries = snapshot.data ?? const [];
                    if (entries.isEmpty) {
                      return const Center(child: Text('Bu belgede satır bulunamadı.'));
                    }
                    var totalVatKurus = 0;
                    final vatByRate = <int, int>{};
                    if (r.isInvoice) {
                      for (final item in entries) {
                        final vat = item.entry.vatFor(isWeighted: item.isWeighted);
                        totalVatKurus += vat;
                        if (vat > 0) {
                          vatByRate[item.entry.vatRate] =
                              (vatByRate[item.entry.vatRate] ?? 0) + vat;
                        }
                      }
                    }
                    final netTotalKurus = summary.computedTotalKurus - totalVatKurus;
                    final vatRatesSorted = vatByRate.entries.toList()
                      ..sort((a, b) => a.key.compareTo(b.key));

                    return Column(
                      children: [
                        Expanded(
                          child: ListView.separated(
                            itemCount: entries.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final item = entries[i];
                              final e = item.entry;
                              final vat = r.isInvoice ? e.vatFor(isWeighted: item.isWeighted) : 0;
                              return ListTile(
                                onTap: () => _editEntry(item),
                                title: Text(item.productName),
                                subtitle: Text(
                                  '${e.barcode}  •  '
                                  '${ScaleBarcode.formatQuantity(e.quantity, isWeighted: item.isWeighted)} × '
                                  '${Money.format(e.unitPurchasePriceKurus, withSymbol: true)}'
                                  '${item.isWeighted ? '/kg' : ''}'
                                  '${r.isInvoice && e.vatRate > 0 ? '  •  KDV %${e.vatRate} (${Money.format(vat, withSymbol: true)})' : ''}'
                                  '${e.expiryDate == null ? '' : '  •  SKT: ${DateFormat('dd.MM.yyyy').format(e.expiryDate!)}'}',
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      Money.format(
                                        e.lineTotalFor(isWeighted: item.isWeighted),
                                        withSymbol: true,
                                      ),
                                      style: theme.textTheme.titleSmall,
                                    ),
                                    const SizedBox(width: 4),
                                    const Icon(Icons.edit_outlined, size: 16),
                                  ],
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
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (r.isInvoice) ...[
                                    _totalRow(
                                      theme,
                                      'KDV hariç toplam',
                                      Money.format(netTotalKurus, withSymbol: true),
                                    ),
                                    const SizedBox(height: 2),
                                    _totalRow(
                                      theme,
                                      vatRatesSorted.isEmpty
                                          ? 'Ödenen KDV'
                                          : 'Ödenen KDV (${vatRatesSorted.map((e) => '%${e.key}: ${Money.format(e.value, withSymbol: true)}').join(', ')})',
                                      Money.format(totalVatKurus, withSymbol: true),
                                    ),
                                    const SizedBox(height: 4),
                                  ],
                                  _totalRow(
                                    theme,
                                    r.isInvoice ? 'Satırlar toplamı (KDV dahil)' : 'Satırlar toplamı',
                                    Money.format(summary.computedTotalKurus, withSymbol: true),
                                  ),
                                  const SizedBox(height: 4),
                                  _totalRow(
                                    theme,
                                    r.isInvoice ? 'Fatura dip toplamı' : 'Fiş dip toplamı',
                                    Money.format(r.totalAmountKurus, withSymbol: true),
                                    bold: true,
                                  ),
                                  if (diff != 0) ...[
                                    const SizedBox(height: 4),
                                    _totalRow(
                                      theme,
                                      'Fark',
                                      '${diff > 0 ? '+' : ''}${Money.format(diff, withSymbol: true)}',
                                      color: theme.colorScheme.error,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }

  Widget _buildPhotoThumb(Receipt r, ThemeData theme) {
    final hasLocal = _hasLocalPhoto(r);
    final hasRemote = _hasRemotePhoto(r);
    return Stack(
      alignment: Alignment.bottomRight,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 56,
            height: 56,
            child: hasLocal
                ? Image.file(File(r.photoLocalPath!), fit: BoxFit.cover)
                : hasRemote
                    ? Image.network(
                        r.photoUrl!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: const Icon(Icons.photo_outlined),
                        ),
                      )
                    : Container(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: const Icon(Icons.photo_outlined),
                      ),
          ),
        ),
        Container(
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: Colors.black54,
            borderRadius: BorderRadius.circular(4),
          ),
          child: const Icon(Icons.zoom_in, size: 14, color: Colors.white),
        ),
      ],
    );
  }

  Widget _totalRow(ThemeData theme, String label, String value,
      {bool bold = false, Color? color}) {
    final style = (bold ? theme.textTheme.titleMedium : theme.textTheme.bodyMedium)
        ?.copyWith(color: color);
    return Row(
      children: [
        Expanded(child: Text(label, style: style)),
        Text(value, style: style),
      ],
    );
  }
}
