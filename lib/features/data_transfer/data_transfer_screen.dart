import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../core/trusted_clock.dart';
import '../../data/product_transfer_service.dart';
import '../../data/supabase_auth_service.dart';
import '../../data/supabase_sync_service.dart';

/// Toplu ürün yükleme (CSV/Excel), dışa aktarma ve tam JSON yedekleme ekranı.
class DataTransferScreen extends StatefulWidget {
  const DataTransferScreen({super.key});

  @override
  State<DataTransferScreen> createState() => _DataTransferScreenState();
}

class _DataTransferScreenState extends State<DataTransferScreen> {
  bool _busy = false;
  final _supaUrl = TextEditingController();
  final _supaKey = TextEditingController();
  bool _autoSync = true;
  DateTime? _lastSyncedAt;

  @override
  void initState() {
    super.initState();
    _loadSupabaseConfig();
  }

  @override
  void dispose() {
    _supaUrl.dispose();
    _supaKey.dispose();
    super.dispose();
  }

  Future<void> _loadSupabaseConfig() async {
    final cfg = await context.read<SupabaseSyncService>().loadConfig();
    if (!mounted) return;
    _supaUrl.text = cfg.url;
    _supaKey.text = cfg.anonKey;
    setState(() {
      _autoSync = cfg.autoSync;
      _lastSyncedAt = cfg.lastSyncedAt;
    });
  }

  SupabaseConfig _currentSupabaseConfig() => SupabaseConfig(
        url: _supaUrl.text.trim(),
        anonKey: _supaKey.text.trim(),
        autoSync: _autoSync,
        lastSyncedAt: _lastSyncedAt,
      );

  SupabaseAuthService? _tryReadAuth() {
    try {
      return context.read<SupabaseAuthService>();
    } catch (_) {
      return null;
    }
  }

  Future<void> _testSupabase() async {
    if (_busy) return;
    final sync = context.read<SupabaseSyncService>();
    final auth = _tryReadAuth();
    final cfg = _currentSupabaseConfig();
    setState(() => _busy = true);
    try {
      await sync.saveConfig(cfg);
      if (cfg.isConfigured && auth != null && !auth.isSignedIn) {
        _showSnack('Supabase ayarları kaydedildi. Devam etmek için giriş yapın.');
        if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
        return;
      }
      await sync.testConnection(cfg);
      _showSnack('Supabase bağlantısı başarılı!');
    } catch (e) {
      _showSnack('$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncSupabase({bool pullOnly = false}) async {
    if (_busy) return;
    final sync = context.read<SupabaseSyncService>();
    final auth = _tryReadAuth();
    final cfg = _currentSupabaseConfig();
    setState(() => _busy = true);
    try {
      await sync.saveConfig(cfg);
      if (cfg.isConfigured && auth != null && !auth.isSignedIn) {
        _showSnack('Supabase ayarları kaydedildi. Devam etmek için giriş yapın.');
        if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
        return;
      }
      final r = pullOnly ? await sync.pullOnly(cfg) : await sync.syncAll(cfg);
      await _loadSupabaseConfig();
      _showSnack(
        pullOnly
            ? 'Buluttan çekildi: ${r.pulledProducts} ürün, ${r.pulledReceipts} fiş, ${r.pulledSales} satış.'
            : 'Senkronize edildi: ${r.pushedProducts} ürün gönderildi, '
                '${r.pulledProducts} ürün / ${r.pulledReceipts} fiş / ${r.pulledSales} satış güncel.',
      );
    } catch (e) {
      _showSnack('Senkronizasyon hatası: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Theme.of(context).colorScheme.error : null,
      ),
    );
  }

  Future<void> _importProducts() async {
    if (_busy) return;
    final service = context.read<ProductTransferService>();
    final sync = context.read<SupabaseSyncService>();
    setState(() => _busy = true);
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'CSV veya Excel dosyası seçin',
        type: FileType.custom,
        allowedExtensions: const ['csv', 'xlsx'],
      );
      if (file == null || !mounted) return;

      final bytes = await file.readAsBytes();
      if (!mounted) return;
      final lowerName = file.name.toLowerCase();
      final inspection = lowerName.endsWith('.xlsx')
          ? service.inspectExcelBytes(bytes)
          : service.inspectCsvBytes(bytes);

      if (inspection.sheets.isEmpty) {
        _showSnack('Dosyada okunabilir veri bulunamadı.', isError: true);
        return;
      }

      final plan = await showDialog<ProductImportPlan>(
        context: context,
        builder: (ctx) => _ColumnMappingDialog(
          fileName: file.name,
          inspection: inspection,
          service: service,
        ),
      );
      if (plan == null || !mounted) return;

      if (plan.products.isEmpty) {
        final msg = plan.errors.isEmpty
            ? 'Dosyada geçerli ürün bulunamadı.'
            : plan.errors.take(3).join('\n');
        _showSnack(msg, isError: true);
        return;
      }

      final preview = await service.previewImport(plan);
      if (!mounted) return;

      final conflictMode = await showDialog<ImportConflictMode>(
        context: context,
        builder: (ctx) => _ImportPreviewDialog(fileName: file.name, preview: preview),
      );
      if (conflictMode == null || !mounted) return;

      final summary = await service.applyImport(plan, conflictMode: conflictMode);
      sync.tryAutoSync();
      _showSnack(
        'Aktarım tamamlandı: ${summary.inserted} eklendi, '
        '${summary.updated} güncellendi, ${summary.skipped} atlandı.',
      );
    } catch (e) {
      _showSnack('İçe aktarma başarısız: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveSampleCsv() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = context.read<ProductTransferService>().sampleCsvBytes();
      final uri = await FilePicker.saveFile(
        dialogTitle: 'Örnek CSV şablonunu kaydet',
        fileName: 'stok_takip_ornek_urunler.csv',
        bytes: bytes,
        mimeType: 'text/csv',
      );
      if (uri != null) _showSnack('Örnek CSV şablonu kaydedildi.');
    } catch (e) {
      _showSnack('Kaydetme başarısız: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportProductsCsv() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await context.read<ProductTransferService>().exportProductsCsvBytes();
      final stamp = DateFormat('yyyyMMdd_HHmm').format(TrustedClock.now());
      final uri = await FilePicker.saveFile(
        dialogTitle: 'Ürün listesini CSV olarak kaydet',
        fileName: 'urunler_$stamp.csv',
        bytes: bytes,
        mimeType: 'text/csv',
      );
      if (uri != null) _showSnack('Ürün listesi CSV olarak kaydedildi.');
    } catch (e) {
      _showSnack('Dışa aktarma başarısız: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportBackupJson() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await context.read<ProductTransferService>().exportBackupJsonBytes();
      final stamp = DateFormat('yyyyMMdd_HHmm').format(TrustedClock.now());
      final uri = await FilePicker.saveFile(
        dialogTitle: 'Tam veritabanı yedeğini kaydet',
        fileName: 'stok_takip_yedek_$stamp.json',
        bytes: bytes,
        mimeType: 'application/json',
      );
      if (uri != null) _showSnack('Tam veritabanı yedeği kaydedildi.');
    } catch (e) {
      _showSnack('Yedekleme başarısız: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreBackupJson() async {
    if (_busy) return;
    final service = context.read<ProductTransferService>();
    final sync = context.read<SupabaseSyncService>();
    setState(() => _busy = true);
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'JSON yedek dosyası seçin',
        type: FileType.custom,
        allowedExtensions: const ['json'],
      );
      if (file == null || !mounted) return;

      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Yedekten geri yüklensin mi?'),
          content: Text(
            '"${file.name}" dosyası geri yüklenecek. '
            'Mevcut tüm ürünler, fişler, alış, satış ve gider kayıtları bu yedekteki verilerle değiştirilir.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Vazgeç')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Geri yükle')),
          ],
        ),
      );
      if (ok != true || !mounted) return;

      final bytes = await file.readAsBytes();
      final summary = await service.restoreBackupJsonBytes(bytes);
      sync.tryAutoSync();
      _showSnack(
        'Yedek yüklendi: ${summary.products} ürün, '
        '${summary.receipts} fiş, ${summary.stockEntries} alış satırı, '
        '${summary.sales} satış, ${summary.expenses} gider.',
      );
    } catch (e) {
      _showSnack('Geri yükleme başarısız: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasEmbeddedSupabase =
        SupabaseConfig.defaultUrl.isNotEmpty && SupabaseConfig.defaultAnonKey.isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('Veri Aktarımı & Yedekleme')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_busy) const LinearProgressIndicator(),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Toplu Ürün Yükle (CSV / Excel)', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 6),
                      const Text(
                        'Her türlü marka/tedarikçi Excel veya CSV listesini yükleyebilirsiniz. '
                        'Çoklu sayfaları, farklı sütun isimlerini ve KDV oranlarını (%0/%1/%10/%20) otomatik tanır; '
                        'gerekirse sütunları tek dokunuşla eşleştirebilirsiniz.',
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: _busy ? null : _importProducts,
                            icon: const Icon(Icons.upload_file),
                            label: const Text('CSV / Excel Seç'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _saveSampleCsv,
                            icon: const Icon(Icons.description_outlined),
                            label: const Text('Örnek CSV Şablonu'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Ürün Listesini Dışa Aktar', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 6),
                      const Text(
                        'Tüm ürünleri Türkçe Excel uyumlu CSV dosyası olarak kaydeder.',
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _exportProductsCsv,
                        icon: const Icon(Icons.download),
                        label: const Text('Ürünleri CSV Olarak Kaydet'),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Tam Veritabanı Yedeği (JSON)', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 6),
                      const Text(
                        'Ürünler, fişler, alış ve satış kayıtlarını tek dosyada yedekler veya geri yükler.',
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: _busy ? null : _exportBackupJson,
                            icon: const Icon(Icons.backup_outlined),
                            label: const Text('Tam Yedek Al'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _restoreBackupJson,
                            icon: const Icon(Icons.restore),
                            label: const Text('Yedekten Geri Yükle'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hasEmbeddedSupabase
                            ? 'Bulut Senkronizasyonu (Aktif)'
                            : 'Supabase Bulut Senkronizasyonu',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _lastSyncedAt == null
                            ? (hasEmbeddedSupabase
                                ? 'İşletme bulut veritabanına otomatik bağlı. '
                                    'İnternet olduğunda veriler tüm cihazlarla otomatik eşitlenir.'
                                : 'İsteğe bağlıdır; ayarlanmazsa uygulama tamamen çevrim dışı çalışır. '
                                    'Tablolar için repodaki supabase/schema.sql dosyasını SQL Editor\'de çalıştırın.')
                            : 'Son senkronizasyon: ${DateFormat('dd.MM.yyyy HH:mm').format(_lastSyncedAt!)}',
                      ),
                      if (context.watch<SupabaseSyncService>().lastSyncError != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          'Son eşitleme hatası: ${context.watch<SupabaseSyncService>().lastSyncError}',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                        ),
                      ],
                      if (!hasEmbeddedSupabase) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: _supaUrl,
                          keyboardType: TextInputType.url,
                          decoration: const InputDecoration(
                            labelText: 'Supabase Project URL',
                            hintText: 'https://xxxx.supabase.co',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _supaKey,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'Supabase Anon Key',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ],
                      const SizedBox(height: 4),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Otomatik senkronizasyon'),
                        subtitle: const Text('Fiş onayından sonra ve 2 dk\'da bir arka planda eşitler'),
                        value: _autoSync,
                        onChanged: _busy
                            ? null
                            : (v) async {
                                setState(() => _autoSync = v);
                                await context
                                    .read<SupabaseSyncService>()
                                    .saveConfig(_currentSupabaseConfig());
                              },
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: _busy ? null : () => _syncSupabase(),
                            icon: const Icon(Icons.sync),
                            label: const Text('Şimdi Senkronize Et'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _busy ? null : () => _syncSupabase(pullOnly: true),
                            icon: const Icon(Icons.cloud_download_outlined),
                            label: const Text('Buluttan Çek'),
                          ),
                          TextButton(
                            onPressed: _busy ? null : _testSupabase,
                            child: const Text('Bağlantıyı Test Et'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ColumnMappingDialog extends StatefulWidget {
  const _ColumnMappingDialog({
    required this.fileName,
    required this.inspection,
    required this.service,
  });

  final String fileName;
  final SpreadsheetInspection inspection;
  final ProductTransferService service;

  @override
  State<_ColumnMappingDialog> createState() => _ColumnMappingDialogState();
}

class _ColumnMappingDialogState extends State<_ColumnMappingDialog> {
  late SheetColumnMapping _mapping;
  late bool _sellIncludesVat;
  late bool _purchaseIncludesVat;
  bool _includeBrand = true;
  bool _includeSize = true;

  bool get _isSingleSheet => widget.inspection.sheets.length == 1;
  ParsedImportSheet get _firstSheet => widget.inspection.sheets.first;

  @override
  void initState() {
    super.initState();
    _mapping = _firstSheet.suggestedMapping;
    _sellIncludesVat = _mapping.sellingPriceIncludesVat;
    _purchaseIncludesVat = _mapping.purchasePriceIncludesVat;
  }

  ProductImportPlan _buildPlan() => widget.service.buildPlanFromInspection(
        widget.inspection,
        singleSheetOverride: _isSingleSheet ? _mapping : null,
        sellingPriceIncludesVatOverride: _sellIncludesVat,
        purchasePriceIncludesVatOverride: _purchaseIncludesVat,
        includeBrandPrefix: _includeBrand,
        includeSizeSuffix: _includeSize,
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = _buildPlan();
    final canContinue = plan.products.isNotEmpty;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      title: const Text('Sütun Eşleştirme'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.fileName, style: theme.textTheme.labelMedium),
              const SizedBox(height: 6),
              Text(
                _isSingleSheet
                    ? 'Sayfa: ${_firstSheet.name} • ${plan.products.length} ürün algılandı'
                    : '${widget.inspection.sheets.length} ürün sayfası algılandı '
                        '(${widget.inspection.sheets.map((s) => s.name).join(', ')}) • '
                        '${plan.products.length} ürün',
                style: theme.textTheme.bodySmall,
              ),
              if (widget.inspection.skippedSheets.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  'Barkodsuz atlanan sayfalar: ${widget.inspection.skippedSheets.join(', ')}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const Divider(height: 18),
              if (_isSingleSheet) ...[
                _colPicker(
                  label: 'Barkod *',
                  value: _mapping.barcodeIdx,
                  onChanged: (v) => setState(() => _mapping = _mapping.copyWith(barcodeIdx: v)),
                ),
                _colPicker(
                  label: 'Ürün Adı *',
                  value: _mapping.nameIdx,
                  onChanged: (v) => setState(() => _mapping = _mapping.copyWith(nameIdx: v)),
                ),
                _colPicker(
                  label: 'Satış Fiyatı (Perakende)',
                  value: _mapping.sellingPriceIdx,
                  onChanged: (v) =>
                      setState(() => _mapping = _mapping.copyWith(sellingPriceIdx: v)),
                ),
                _colPicker(
                  label: 'Alış Fiyatı (Toptan)',
                  value: _mapping.purchasePriceIdx,
                  onChanged: (v) =>
                      setState(() => _mapping = _mapping.copyWith(purchasePriceIdx: v)),
                ),
                _colPicker(
                  label: 'KDV Oranı',
                  value: _mapping.vatIdx,
                  onChanged: (v) => setState(() => _mapping = _mapping.copyWith(vatIdx: v)),
                ),
                _colPicker(
                  label: 'Koli İçi',
                  value: _mapping.packIdx,
                  onChanged: (v) => setState(() => _mapping = _mapping.copyWith(packIdx: v)),
                ),
                _colPicker(
                  label: 'Gramaj / Boyut (ada eklenir)',
                  value: _mapping.sizeIdx,
                  onChanged: (v) => setState(() => _mapping = _mapping.copyWith(sizeIdx: v)),
                ),
                _colPicker(
                  label: 'Marka (adın başına eklenir)',
                  value: _mapping.brandIdx,
                  onChanged: (v) => setState(() => _mapping = _mapping.copyWith(brandIdx: v)),
                ),
                _colPicker(
                  label: 'Mevcut Stok',
                  value: _mapping.stockIdx,
                  onChanged: (v) => setState(() => _mapping = _mapping.copyWith(stockIdx: v)),
                ),
              ] else ...[
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Markayı ürün adının başına ekle'),
                  value: _includeBrand,
                  onChanged: (v) => setState(() => _includeBrand = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Gramaj / ml bilgisini ürün adına ekle'),
                  value: _includeSize,
                  onChanged: (v) => setState(() => _includeSize = v ?? true),
                ),
              ],
              const Divider(height: 16),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Dosyadaki satış fiyatı KDV dahil'),
                subtitle: const Text('İşaretliyse KDV düşülerek KDV hariç kaydedilir'),
                value: _sellIncludesVat,
                onChanged: (v) => setState(() => _sellIncludesVat = v ?? false),
              ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Dosyadaki alış fiyatı KDV dahil'),
                subtitle: const Text('İşaretliyse KDV düşülerek KDV hariç kaydedilir'),
                value: _purchaseIncludesVat,
                onChanged: (v) => setState(() => _purchaseIncludesVat = v ?? false),
              ),
              if (plan.products.isNotEmpty) ...[
                const Divider(height: 16),
                Text('Örnek önizleme (ilk ${plan.products.length > 2 ? 2 : plan.products.length} ürün):',
                    style: theme.textTheme.labelMedium),
                const SizedBox(height: 4),
                for (final p in plan.products.take(2))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• ${p.barcode} | ${p.name}\n'
                      '  Alış: ${Money.format(p.purchasePriceKurus, withSymbol: true)} • '
                      'Satış: ${Money.format(p.sellingPriceKurus, withSymbol: true)} (KDV hariç) • %${p.vatRate} KDV',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')),
        FilledButton(
          onPressed: canContinue ? () => Navigator.pop(context, plan) : null,
          child: Text('Devam Et (${plan.products.length} ürün)'),
        ),
      ],
    );
  }

  Widget _colPicker({
    required String label,
    required int value,
    required ValueChanged<int> onChanged,
  }) {
    final headers = _firstSheet.headers;
    final items = <DropdownMenuItem<int>>[
      const DropdownMenuItem(value: -1, child: Text('— Kullanma —')),
      for (var i = 0; i < headers.length; i++)
        DropdownMenuItem(
          value: i,
          child: Text(
            headers[i].isEmpty ? 'Sütun ${i + 1}' : '${i + 1}. ${headers[i]}',
            overflow: TextOverflow.ellipsis,
          ),
        ),
    ];
    final safeValue = (value >= -1 && value < headers.length) ? value : -1;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: DropdownButtonFormField<int>(
        initialValue: safeValue,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
        items: items,
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }
}

class _ImportPreviewDialog extends StatefulWidget {
  const _ImportPreviewDialog({required this.fileName, required this.preview});
  final String fileName;
  final ProductImportPreview preview;

  @override
  State<_ImportPreviewDialog> createState() => _ImportPreviewDialogState();
}

class _ImportPreviewDialogState extends State<_ImportPreviewDialog> {
  ImportConflictMode _mode = ImportConflictMode.skipExisting;

  @override
  Widget build(BuildContext context) {
    final p = widget.preview;
    final errors = p.plan.errors;
    return AlertDialog(
      title: const Text('İçe Aktarma Önizlemesi'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.fileName, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 8),
            Text('• Yeni eklenecek ürün: ${p.newCount}'),
            Text('• Zaten kayıtlı barkod: ${p.existingCount}'),
            if (errors.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Hatalı satır (${errors.length}) atlanacak:',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              for (final e in errors.take(5))
                Text('  - $e', style: Theme.of(context).textTheme.bodySmall),
            ],
            if (p.existingCount > 0) ...[
              const SizedBox(height: 12),
              const Text('Zaten kayıtlı barkodlar için:'),
              const SizedBox(height: 6),
              SegmentedButton<ImportConflictMode>(
                segments: const [
                  ButtonSegment(
                    value: ImportConflictMode.skipExisting,
                    label: Text('Atla'),
                  ),
                  ButtonSegment(
                    value: ImportConflictMode.updateExisting,
                    label: Text('Ad/fiyat güncelle'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (s) => setState(() => _mode = s.first),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')),
        FilledButton(
          onPressed: () => Navigator.pop(context, _mode),
          child: const Text('İçe Aktar'),
        ),
      ],
    );
  }
}
