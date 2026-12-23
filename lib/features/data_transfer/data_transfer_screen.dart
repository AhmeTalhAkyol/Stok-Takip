import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../data/product_transfer_service.dart';

/// Toplu ürün yükleme (CSV/Excel), dışa aktarma ve tam JSON yedekleme ekranı.
class DataTransferScreen extends StatefulWidget {
  const DataTransferScreen({super.key});

  @override
  State<DataTransferScreen> createState() => _DataTransferScreenState();
}

class _DataTransferScreenState extends State<DataTransferScreen> {
  bool _busy = false;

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
    setState(() => _busy = true);
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'CSV veya Excel dosyası seçin',
        type: FileType.custom,
        allowedExtensions: const ['csv', 'xlsx'],
      );
      if (file == null || !mounted) return;

      final bytes = await file.readAsBytes();
      final lowerName = file.name.toLowerCase();
      final plan = lowerName.endsWith('.xlsx')
          ? service.parseExcelBytes(bytes)
          : service.parseCsvBytes(bytes);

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
      final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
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
      final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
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
            'Mevcut tüm ürünler, fişler ve alış kayıtları bu yedekteki verilerle değiştirilir.',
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
      _showSnack(
        'Yedek yüklendi: ${summary.products} ürün, '
        '${summary.receipts} fiş, ${summary.stockEntries} alış satırı.',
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
                        'Beklenen sütunlar: barkod, urun_adi, satis_fiyati (opsiyonel: mevcut_stok, koli_ici). '
                        'Baştaki sıfırları korumak için Excel\'de barkod sütununu "Metin" biçiminde tutun.',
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
                        'Ürünler, fişler ve tüm alış kayıtlarını tek dosyada yedekler veya geri yükler.',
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
            ],
          ),
        ),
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
