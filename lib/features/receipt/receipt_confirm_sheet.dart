import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/money.dart';
import '../../core/receipt_photo_helper.dart';
import 'receipt_draft.dart';

/// Fiş onay paneli. Kullanıcı fişin dip toplamını girer; hesaplanan toplamla
/// karşılaştırılır. Onaylanırsa girilen dip toplam (kuruş) döner.
Future<int?> showReceiptConfirmSheet(BuildContext context, ReceiptDraft draft) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => ReceiptConfirmSheet(draft: draft),
  );
}

class ReceiptConfirmSheet extends StatefulWidget {
  const ReceiptConfirmSheet({super.key, required this.draft});
  final ReceiptDraft draft;

  @override
  State<ReceiptConfirmSheet> createState() => _ReceiptConfirmSheetState();
}

class _ReceiptConfirmSheetState extends State<ReceiptConfirmSheet> {
  final _total = TextEditingController();
  bool _acceptDifference = false;

  @override
  void initState() {
    super.initState();
    _total.addListener(() => setState(() => _acceptDifference = false));
  }

  @override
  void dispose() {
    _total.dispose();
    super.dispose();
  }

  int? get _entered => Money.parseToKurus(_total.text);
  int get _computed => widget.draft.totalKurus;
  int? get _diff => _entered == null ? null : _entered! - _computed;

  bool get _canSave {
    final d = _diff;
    if (d == null) return false;
    return d == 0 || _acceptDifference;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final draft = widget.draft;
    final diff = _diff;
    final ok = diff == 0;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(draft.isInvoice ? 'Fatura Onayı' : 'Fiş Onayı', style: theme.textTheme.titleLarge),
                const SizedBox(height: 4),
                Text('${draft.docType.label}  •  ${draft.supplierName}  •  ${DateFormat('dd.MM.yyyy').format(draft.receiptDate)}'
                    '${draft.receiptNo == null ? '' : '  •  No: ${draft.receiptNo}'}'),
                const SizedBox(height: 12),
                _row(theme, 'Kalem / miktar', '${draft.lines.length} kalem (${draft.formattedQuantitySummary})'),
                if (draft.isInvoice) ...[
                  _row(theme, 'KDV hariç ara toplam', Money.format(draft.netTotalKurus, withSymbol: true)),
                  _row(
                    theme,
                    draft.vatBreakdown.isEmpty
                        ? 'Toplam KDV'
                        : 'Toplam KDV (${draft.vatBreakdown.entries.map((e) => '%${e.key}: ${Money.format(e.value, withSymbol: true)}').join(', ')})',
                    Money.format(draft.totalVatKurus, withSymbol: true),
                  ),
                ],
                _row(
                  theme,
                  draft.isInvoice ? 'Hesaplanan toplam (KDV dahil)' : 'Hesaplanan toplam',
                  Money.format(_computed, withSymbol: true),
                  bold: true,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _total,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                  style: theme.textTheme.headlineSmall,
                  decoration: InputDecoration(
                    labelText: draft.isInvoice ? 'Fatura dip toplamı (₺)' : 'Fiş dip toplamı (₺)',
                    suffixText: '₺',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: 'Hesaplananı kullan',
                      icon: const Icon(Icons.content_copy),
                      onPressed: () => _total.text = Money.format(_computed),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                if (diff != null)
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: ok ? Colors.green.withValues(alpha: 0.12) : theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(ok ? Icons.check_circle : Icons.warning_amber,
                            color: ok ? Colors.green : theme.colorScheme.error),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(ok
                              ? 'Toplamlar eşleşiyor.'
                              : 'Fark: ${diff > 0 ? '+' : ''}${Money.format(diff, withSymbol: true)} '
                                  '(${draft.isInvoice ? 'fatura' : 'fiş'} ${diff > 0 ? 'fazla' : 'eksik'})'),
                        ),
                      ],
                    ),
                  ),
                if (diff != null && !ok)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _acceptDifference,
                    onChanged: (v) => setState(() => _acceptDifference = v ?? false),
                    title: const Text('Farkı kontrol ettim, yine de kaydet'),
                  ),
                const SizedBox(height: 8),
                _buildPhotoSection(theme, draft),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Geri dön'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        onPressed: _canSave ? () => Navigator.pop(context, _entered) : null,
                        icon: const Icon(Icons.save),
                        label: const Text('Onayla ve kaydet'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPhotoSection(ThemeData theme, ReceiptDraft draft) {
    final path = draft.photoLocalPath;
    final hasFile = path != null && path.isNotEmpty && File(path).existsSync();
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          if (hasFile)
            GestureDetector(
              onTap: () => ReceiptPhotoHelper.showViewer(
                context,
                localPath: path,
                title: '${draft.docType.label} Fotoğrafı',
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.file(File(path), width: 48, height: 48, fit: BoxFit.cover),
              ),
            )
          else
            Icon(Icons.photo_camera_outlined, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              hasFile
                  ? '${draft.docType.label} fotoğrafı eklendi'
                  : '${draft.docType.label} fotoğrafı (opsiyonel)',
              style: theme.textTheme.bodyMedium,
            ),
          ),
          if (hasFile)
            IconButton(
              tooltip: 'Fotoğrafı kaldır',
              icon: const Icon(Icons.close, size: 20),
              onPressed: () => setState(() => draft.setPhotoLocalPath(null)),
            ),
          TextButton.icon(
            onPressed: () async {
              final saved = await ReceiptPhotoHelper.pickAndSave(context, draft.id);
              if (saved != null && mounted) {
                setState(() => draft.setPhotoLocalPath(saved));
              }
            },
            icon: Icon(hasFile ? Icons.refresh : Icons.add_a_photo_outlined, size: 18),
            label: Text(hasFile ? 'Değiştir' : 'Ekle'),
          ),
        ],
      ),
    );
  }

  Widget _row(ThemeData theme, String label, String value, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            Text(value, style: bold ? theme.textTheme.titleMedium : null),
          ],
        ),
      );
}
