import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../core/trusted_clock.dart';
import '../../data/draft_store.dart';
import '../../domain/models.dart';

import 'receipt_draft.dart';
import 'receipt_session_screen.dart';

/// Mal kabul fiş / fatura başlangıç formu: belge türü, tedarikçi, tarih, opsiyonel belge no.
class ReceiptStartScreen extends StatefulWidget {
  const ReceiptStartScreen({
    super.key,
    this.clockSyncTick = 0,
    this.initialDocType = ReceiptType.receipt,
  });

  /// İnternet saati güncellendiğinde kullanıcı tarihi elle değiştirmediyse varsayılan tarihi yeniler.
  final int clockSyncTick;
  final ReceiptType initialDocType;

  @override
  State<ReceiptStartScreen> createState() => _ReceiptStartScreenState();
}

class _ReceiptStartScreenState extends State<ReceiptStartScreen> {
  final _formKey = GlobalKey<FormState>();
  final _supplier = TextEditingController();
  final _receiptNo = TextEditingController();
  DateTime _date = DateUtils.dateOnly(TrustedClock.now());
  bool _dateManuallyPicked = false;
  late ReceiptType _docType = widget.initialDocType;
  ReceiptDraft? _pending; // yarım kalan taslak

  @override
  void initState() {
    super.initState();
    _loadPending();
  }

  @override
  void didUpdateWidget(covariant ReceiptStartScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clockSyncTick != widget.clockSyncTick && !_dateManuallyPicked) {
      final today = DateUtils.dateOnly(TrustedClock.now());
      if (today != _date) {
        setState(() => _date = today);
      }
    }
  }

  Future<void> _loadPending() async {
    final d = await context.read<DraftStore>().load();
    if (mounted) setState(() => _pending = d);
  }

  Future<void> _openSession(ReceiptDraft draft) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ReceiptSessionScreen(draft: draft)),
    );
    if (!mounted) return;
    if (saved == true) {
      _supplier.clear();
      _receiptNo.clear();
      _date = DateUtils.dateOnly(TrustedClock.now());
      _dateManuallyPicked = false;
    }
    await _loadPending();
  }

  Future<void> _discardPending() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Yarım kalan fiş silinsin mi?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Vazgeç')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sil')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await context.read<DraftStore>().clear();
    await _loadPending();
  }

  @override
  void dispose() {
    _supplier.dispose();
    _receiptNo.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = TrustedClock.now();
    final maxDate = now.add(const Duration(days: 365));
    final lastDate = _date.isAfter(maxDate) ? _date : maxDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: lastDate,
    );
    if (picked != null) {
      setState(() {
        _date = picked;
        _dateManuallyPicked = true;
      });
    }
  }

  Future<void> _start() async {
    if (!_formKey.currentState!.validate()) return;
    if (_pending != null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Önce yarım kalan fişe devam edin veya silin.')));
      return;
    }
    final no = _receiptNo.text.trim();
    await _openSession(ReceiptDraft(
      supplierName: _supplier.text.trim(),
      receiptDate: _date,
      receiptNo: no.isEmpty ? null : no,
      docType: _docType,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final isInvoice = _docType == ReceiptType.invoice;
    return Scaffold(
      appBar: AppBar(title: Text(isInvoice ? 'Mal Kabul Faturası' : 'Mal Kabul Fişi')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Form(
            key: _formKey,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_pending != null) ...[
                  Card(
                    color: Theme.of(context).colorScheme.tertiaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _pending!.isInvoice ? 'Yarım kalan fatura' : 'Yarım kalan fiş',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text('${_pending!.docType.label} • ${_pending!.supplierName} • '
                              '${DateFormat('dd.MM.yyyy').format(_pending!.receiptDate)} • '
                              '${_pending!.lines.length} kalem • '
                              '${Money.format(_pending!.totalKurus, withSymbol: true)}'),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              TextButton(onPressed: _discardPending, child: const Text('Sil')),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: () => _openSession(_pending!),
                                child: const Text('Devam et'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                SegmentedButton<ReceiptType>(
                  segments: const [
                    ButtonSegment(
                      value: ReceiptType.receipt,
                      label: Text('Fiş (KDV\'siz)'),
                      icon: Icon(Icons.receipt_outlined),
                    ),
                    ButtonSegment(
                      value: ReceiptType.invoice,
                      label: Text('Fatura (KDV\'li)'),
                      icon: Icon(Icons.description_outlined),
                    ),
                  ],
                  selected: {_docType},
                  onSelectionChanged: (s) => setState(() => _docType = s.first),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _supplier,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'Tedarikçi *',
                    prefixIcon: Icon(Icons.local_shipping_outlined),
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? 'Tedarikçi zorunlu' : null,
                ),
                const SizedBox(height: 12),
                InkWell(
                  onTap: _pickDate,
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText: isInvoice ? 'Fatura tarihi' : 'Fiş tarihi',
                      prefixIcon: const Icon(Icons.event),
                      border: const OutlineInputBorder(),
                    ),
                    child: Text(DateFormat('dd.MM.yyyy').format(_date)),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _receiptNo,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _start(),
                  decoration: InputDecoration(
                    labelText: isInvoice ? 'Fatura no (opsiyonel)' : 'Fiş / irsaliye no (opsiyonel)',
                    prefixIcon: const Icon(Icons.receipt_long_outlined),
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _start,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(isInvoice ? 'Faturayı Başlat' : 'Fişi Başlat'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
