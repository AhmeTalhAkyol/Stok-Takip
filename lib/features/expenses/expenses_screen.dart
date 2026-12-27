import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../core/money.dart';
import '../../core/trusted_clock.dart';
import '../../data/expense_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';

const _expenseMonthNames = [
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

/// Admin gider/masraf yönetim ekranı (kira, maaş, elektrik, yemek, günlük ihtiyaç vb.).
class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key});

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  ({int year, int month})? _selectedMonth;
  List<({int year, int month})> _months = const [];
  List<Expense> _items = const [];
  ExpenseSummary _summary = ExpenseSummary.empty;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    final now = TrustedClock.now();
    _selectedMonth = (year: now.year, month: now.month);
    _load();
  }

  Future<void> _load() async {
    final repo = context.read<ExpenseRepository>();
    setState(() => _loading = true);

    final now = TrustedClock.now();
    final dbMonths = await repo.listAvailableMonths();
    final monthSet = <({int year, int month})>{...dbMonths};
    for (var i = 0; i < 6; i++) {
      final d = DateTime(now.year, now.month - i, 1);
      monthSet.add((year: d.year, month: d.month));
    }
    final months = monthSet.toList()
      ..sort((a, b) {
        final y = b.year.compareTo(a.year);
        return y != 0 ? y : b.month.compareTo(a.month);
      });

    DateTime? from;
    DateTime? to;
    final ym = _selectedMonth;
    if (ym != null) {
      from = DateTime(ym.year, ym.month, 1);
      to = DateTime(ym.month == 12 ? ym.year + 1 : ym.year, ym.month == 12 ? 1 : ym.month + 1, 1);
    }

    final items = await repo.listExpenses(from: from, to: to);
    final summary = await repo.getSummary(from: from, to: to);
    if (!mounted) return;
    setState(() {
      _months = months;
      _items = items;
      _summary = summary;
      _loading = false;
    });
  }

  Future<void> _refreshWithSync() async {
    SupabaseSyncService? sync;
    try {
      sync = context.read<SupabaseSyncService>();
    } catch (_) {}
    if (sync != null) await sync.trySyncOnRefresh();
    if (mounted) await _load();
  }

  Future<void> _openEditor({Expense? existing}) async {
    final repo = context.read<ExpenseRepository>();
    SupabaseSyncService? sync;
    try {
      sync = context.read<SupabaseSyncService>();
    } catch (_) {}
    final messenger = ScaffoldMessenger.of(context);

    final res = await showModalBottomSheet<({String action, Expense? expense})>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => _ExpenseEditSheet(existing: existing),
    );
    if (res == null) return;

    if (res.action == 'delete' && existing != null) {
      await repo.softDelete(existing.id);
      sync?.tryAutoSync();
      messenger.showSnackBar(const SnackBar(content: Text('Gider kaydı silindi.')));
      await _load();
    } else if (res.action == 'save' && res.expense != null) {
      if (existing == null) {
        await repo.insert(res.expense!);
      } else {
        await repo.update(res.expense!);
      }
      sync?.tryAutoSync();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            existing == null ? 'Gider kaydedildi.' : 'Gider güncellendi.',
          ),
        ),
      );
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sortedCategories = _summary.byCategory.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Scaffold(
      appBar: AppBar(title: const Text('Giderler & Masraflar')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.add),
        label: const Text('Gider Ekle'),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              if (_months.isNotEmpty)
                SizedBox(
                  height: 48,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
                            label: Text('${_expenseMonthNames[ym.month - 1]} ${ym.year}'),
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
              if (!_loading)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  child: Card(
                    color: theme.colorScheme.errorContainer.withValues(alpha: 0.45),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _selectedMonth == null
                                          ? 'Toplam Gider (${_summary.count} kayıt)'
                                          : '${_expenseMonthNames[_selectedMonth!.month - 1]} ${_selectedMonth!.year} Giderleri (${_summary.count})',
                                      style: theme.textTheme.labelMedium,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      Money.format(_summary.totalKurus, withSymbol: true),
                                      style: theme.textTheme.headlineSmall?.copyWith(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    'Nakit: ${Money.format(_summary.cashTotalKurus, withSymbol: true)}',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                  Text(
                                    'Banka/Kart: ${Money.format(_summary.cardTotalKurus, withSymbol: true)}',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ],
                          ),
                          if (sortedCategories.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (final c in sortedCategories)
                                  Chip(
                                    visualDensity: VisualDensity.compact,
                                    label: Text(
                                      '${c.key}: ${Money.format(c.value, withSymbol: true)}',
                                      style: theme.textTheme.labelSmall,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : RefreshIndicator(
                        onRefresh: _refreshWithSync,
                        child: _items.isEmpty
                            ? ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                children: const [
                                  SizedBox(height: 120),
                                  Center(
                                    child: Text(
                                      'Bu dönemde gider kaydı yok.\n'
                                      'Sağ alttan kira, maaş, fatura veya günlük masraf ekleyebilirsiniz.',
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                ],
                              )
                            : ListView.separated(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: const EdgeInsets.fromLTRB(12, 0, 12, 88),
                                itemCount: _items.length,
                                separatorBuilder: (_, _) => const SizedBox(height: 6),
                                itemBuilder: (_, i) {
                                  final e = _items[i];
                                  return Card(
                                    child: ListTile(
                                      onTap: () => _openEditor(existing: e),
                                      title: Text(e.category, style: theme.textTheme.titleMedium),
                                      subtitle: Text(
                                        '${DateFormat('dd.MM.yyyy').format(e.expenseDate)}  •  '
                                        '${e.paymentMethod == PaymentMethod.card ? 'Banka / Kart' : 'Nakit (Kasadan)'}'
                                        '${(e.note ?? '').isEmpty ? '' : '\n${e.note}'}',
                                      ),
                                      trailing: Text(
                                        '-${Money.format(e.amountKurus, withSymbol: true)}',
                                        style: theme.textTheme.titleSmall?.copyWith(
                                          color: theme.colorScheme.error,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  );
                                },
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

class _ExpenseEditSheet extends StatefulWidget {
  const _ExpenseEditSheet({this.existing});
  final Expense? existing;

  @override
  State<_ExpenseEditSheet> createState() => _ExpenseEditSheetState();
}

class _ExpenseEditSheetState extends State<_ExpenseEditSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountCtrl;
  late final TextEditingController _noteCtrl;
  late String _category;
  late PaymentMethod _paymentMethod;
  late DateTime _date;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _amountCtrl = TextEditingController(
      text: e != null ? Money.format(e.amountKurus) : '',
    );
    _noteCtrl = TextEditingController(text: e?.note ?? '');
    _category = e?.category ?? Expense.defaultCategories.first;
    _paymentMethod = e?.paymentMethod ?? PaymentMethod.cash;
    _date = e?.expenseDate ?? TrustedClock.now();
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      helpText: 'Gider Tarihi',
    );
    if (picked != null && mounted) {
      setState(() {
        _date = DateTime(picked.year, picked.month, picked.day, _date.hour, _date.minute);
      });
    }
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final kurus = Money.parseToKurus(_amountCtrl.text)!;
    final note = _noteCtrl.text.trim();
    final expense = Expense(
      id: widget.existing?.id ?? const Uuid().v4(),
      expenseDate: _date,
      category: _category,
      amountKurus: kurus,
      paymentMethod: _paymentMethod,
      note: note.isEmpty ? null : note,
    );
    Navigator.pop(context, (action: 'save', expense: expense));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isEdit = widget.existing != null;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          isEdit ? 'Gideri Düzenle' : 'Yeni Gider Ekle',
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      if (isEdit)
                        IconButton(
                          tooltip: 'Gideri Sil',
                          color: theme.colorScheme.error,
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('Gider silinsin mi?'),
                                content: const Text('Bu gider kaydı listeden ve net kâr hesabından kaldırılacak.'),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('Vazgeç'),
                                  ),
                                  FilledButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text('Sil'),
                                  ),
                                ],
                              ),
                            );
                            if (ok == true && context.mounted) {
                              Navigator.pop(context, (action: 'delete', expense: null));
                            }
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final cat in Expense.defaultCategories)
                        ChoiceChip(
                          label: Text(cat),
                          selected: _category == cat,
                          onSelected: (_) => setState(() => _category = cat),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _amountCtrl,
                    autofocus: !isEdit,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                    textInputAction: TextInputAction.next,
                    style: theme.textTheme.headlineSmall,
                    decoration: const InputDecoration(
                      labelText: 'Tutar (₺) *',
                      suffixText: '₺',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) {
                      final k = Money.parseToKurus(v ?? '');
                      if (k == null || k <= 0) return 'Geçerli bir tutar girin';
                      return null;
                    },
                  ),
                  const SizedBox(height: 10),
                  SegmentedButton<PaymentMethod>(
                    segments: const [
                      ButtonSegment(
                        value: PaymentMethod.cash,
                        label: Text('Nakit (Kasadan)'),
                        icon: Icon(Icons.payments_outlined),
                      ),
                      ButtonSegment(
                        value: PaymentMethod.card,
                        label: Text('Banka / Kart'),
                        icon: Icon(Icons.credit_card),
                      ),
                    ],
                    selected: {_paymentMethod},
                    onSelectionChanged: (s) => setState(() => _paymentMethod = s.first),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today_outlined, size: 18),
                    label: Text('Tarih: ${DateFormat('dd.MM.yyyy').format(_date)}'),
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _noteCtrl,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _submit(),
                    decoration: const InputDecoration(
                      labelText: 'Açıklama (opsiyonel)',
                      hintText: 'Örn: Aralık ayı elektrik faturası, personel maaşı...',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Vazgeç'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: FilledButton.icon(
                          onPressed: _submit,
                          icon: const Icon(Icons.check),
                          label: Text(isEdit ? 'Güncelle' : 'Gideri Kaydet'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
