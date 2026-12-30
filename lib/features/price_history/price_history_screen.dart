import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';

import '../../core/barcode_scanner_view.dart';
import '../../core/money.dart';
import '../../core/scale_barcode.dart';
import '../../data/product_repository.dart';
import '../../data/supabase_sync_service.dart';
import '../../domain/models.dart';

/// Ürün Fiyat Geçmişi sekmesi: ürün adı/barkod ile arama, seçilen ürünün
/// sabit geçmiş alış fiyatlarını grafik ve kronolojik liste olarak gösterir.
class PriceHistoryScreen extends StatefulWidget {
  const PriceHistoryScreen({super.key, this.refreshTick = 0});
  final int refreshTick;

  @override
  State<PriceHistoryScreen> createState() => _PriceHistoryScreenState();
}

class _PriceHistoryScreenState extends State<PriceHistoryScreen> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  List<ProductSearchResult> _results = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PriceHistoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTick != widget.refreshTick) {
      _load();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), _load);
  }

  Future<void> _load() async {
    final repo = context.read<ProductRepository>();
    setState(() => _loading = true);
    final res = await repo.listAll(query: _search.text, includeInactive: true, limit: 150);
    // Önce alış kaydı olan ürünleri öne çıkar
    res.sort((a, b) {
      final ha = a.lastPurchase != null ? 0 : 1;
      final hb = b.lastPurchase != null ? 0 : 1;
      if (ha != hb) return ha - hb;
      return 0;
    });
    if (!mounted) return;
    setState(() {
      _results = res;
      _loading = false;
    });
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

  Future<void> _scanBarcode() async {
    _focus.unfocus();
    final code = await scanSingleBarcode(context, title: 'Fiyat Geçmişi - Barkod Okut');
    if (code == null || !mounted) return;
    _search.text = code;
    _search.selection = TextSelection.collapsed(offset: code.length);
    await _load();
    if (mounted && _results.length == 1) {
      _openDetail(_results.first.product);
    }
  }

  void _openDetail(Product product) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProductPriceHistoryDetailScreen(product: product),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Ürün Fiyat Geçmişi')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: TextField(
                  controller: _search,
                  focusNode: _focus,
                  textInputAction: TextInputAction.search,
                  onChanged: _onChanged,
                  onSubmitted: (_) => _load(),
                  decoration: InputDecoration(
                    hintText: 'Ürün adı veya barkod ara',
                    prefixIcon: IconButton(
                      tooltip: isCameraScannerSupported
                          ? 'Kamera ile barkod okut'
                          : 'Barkod okut / gir',
                      icon: const Icon(Icons.qr_code_scanner),
                      onPressed: _scanBarcode,
                    ),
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
              if (_loading) const LinearProgressIndicator(),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _refreshWithSync,
                  child: _results.isEmpty && !_loading
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: const [
                            SizedBox(
                              height: 260,
                              child: Center(child: Text('Eşleşen ürün bulunamadı.')),
                            ),
                          ],
                        )
                      : ListView.separated(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                          itemCount: _results.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, i) {
                            final item = _results[i];
                            final p = item.product;
                            final last = item.lastPurchase;
                            final unitSuffix = p.isWeighted ? '/kg' : '';
                            final sellGross = p.sellingPriceWithVatKurus;
                            final costGross = last?.unitPriceKurus ?? p.purchasePriceWithVatKurus;
                            final profitPct = Money.profitPercent(costGross, sellGross);
                            return Card(
                              clipBehavior: Clip.antiAlias,
                              child: ListTile(
                                onTap: () => _openDetail(p),
                                title: Text(p.name),
                                subtitle: Text(
                                  last == null
                                      ? '${p.barcode}'
                                          '${costGross > 0 ? '  •  Alış: ${Money.format(costGross, withSymbol: true)}$unitSuffix' : ''}'
                                      : '${p.barcode}  •  Son alış (${DateFormat('dd.MM.yyyy').format(last.date)}): '
                                          '${Money.format(last.unitPriceKurus, withSymbol: true)}$unitSuffix',
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Column(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        if (sellGross > 0)
                                          Text(
                                            '${Money.format(sellGross, withSymbol: true)}$unitSuffix',
                                            style: theme.textTheme.titleSmall,
                                          ),
                                        if (profitPct != null)
                                          Text(
                                            Money.formatProfitPercent(profitPct),
                                            style: theme.textTheme.labelSmall?.copyWith(
                                              color: profitPct >= 0
                                                  ? Colors.green
                                                  : theme.colorScheme.error,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(width: 4),
                                    const Icon(Icons.show_chart, size: 20),
                                  ],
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

class ProductPriceHistoryDetailScreen extends StatefulWidget {
  const ProductPriceHistoryDetailScreen({super.key, required this.product});
  final Product product;

  @override
  State<ProductPriceHistoryDetailScreen> createState() => _ProductPriceHistoryDetailScreenState();
}

class _ProductPriceHistoryDetailScreenState extends State<ProductPriceHistoryDetailScreen> {
  late Product _product = widget.product;
  List<PurchaseHistoryPoint> _history = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = context.read<ProductRepository>();
    setState(() => _loading = true);
    final fresh = await repo.getByBarcode(_product.barcode);
    final list = await repo.purchaseHistory(_product.barcode);
    if (!mounted) return;
    setState(() {
      if (fresh != null) _product = fresh;
      _history = list;
      _loading = false;
    });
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

  @override
  Widget build(BuildContext context) {
    final p = _product;
    final theme = Theme.of(context);
    final unitSuffix = p.isWeighted ? '/kg' : '';

    return Scaffold(
      appBar: AppBar(title: Text(p.name)),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _history.isEmpty
                  ? _buildEmptyWithActivePrices(theme, p, unitSuffix)
                  : _buildContent(theme, p, unitSuffix),
        ),
      ),
    );
  }

  Widget _buildEmptyWithActivePrices(ThemeData theme, Product p, String unitSuffix) {
    final sell = p.sellingPriceWithVatKurus;
    final cost = p.purchasePriceWithVatKurus;
    final profitKurus = sell - cost;
    final pct = Money.profitPercent(cost, sell);

    return RefreshIndicator(
      onRefresh: _refreshWithSync,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${p.barcode}  •  Aktif Fiyatlar', style: theme.textTheme.bodySmall),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      _stat(
                        theme,
                        'Aktif Satış',
                        sell > 0 ? '${Money.format(sell, withSymbol: true)}$unitSuffix' : '-',
                      ),
                      _stat(
                        theme,
                        'Aktif Alış',
                        cost > 0 ? '${Money.format(cost, withSymbol: true)}$unitSuffix' : '-',
                      ),
                      if (pct != null)
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Kâr Oranı', style: theme.textTheme.labelSmall),
                              Text(
                                '${profitKurus > 0 ? '+' : ''}${Money.format(profitKurus, withSymbol: true)} '
                                '(${Money.formatProfitPercent(pct)})',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: profitKurus >= 0
                                      ? Colors.green
                                      : theme.colorScheme.error,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Henüz mal kabul fişi/faturası kaydı yok.\n'
              'Mal kabul onayladıkça tarihsel alış fiyat grafiği burada oluşur.',
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContent(ThemeData theme, Product p, String unitSuffix) {
    final prices = _history.map((e) => e.unitPriceKurus).toList();
    final minPrice = prices.reduce(math.min);
    final maxPrice = prices.reduce(math.max);
    final firstPrice = prices.first;
    final lastPrice = prices.last;
    final totalChangeKurus = lastPrice - firstPrice;
    final pctChange =
        firstPrice > 0 ? ((totalChangeKurus * 1000) / firstPrice).round() / 10.0 : null;

    // Liste en yeni üstte, ancak fark bir önceki kronolojik alışa göre hesaplanır
    final reversed = _history.reversed.toList();

    return RefreshIndicator(
      onRefresh: _refreshWithSync,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${p.barcode}  •  ${_history.length} alış kaydı',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      if (pctChange != null && _history.length > 1)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: totalChangeKurus > 0
                                ? theme.colorScheme.errorContainer
                                : totalChangeKurus < 0
                                    ? Colors.green.withValues(alpha: 0.16)
                                    : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '${totalChangeKurus > 0 ? '+' : ''}${pctChange.toStringAsFixed(1).replaceAll('.', ',')}%',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: totalChangeKurus > 0
                                  ? theme.colorScheme.error
                                  : totalChangeKurus < 0
                                      ? Colors.green
                                      : null,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      _stat(theme, 'Son Alış', '${Money.format(lastPrice, withSymbol: true)}$unitSuffix'),
                      _stat(theme, 'En Düşük', '${Money.format(minPrice, withSymbol: true)}$unitSuffix'),
                      _stat(theme, 'En Yüksek', '${Money.format(maxPrice, withSymbol: true)}$unitSuffix'),
                    ],
                  ),
                  if (p.sellingPriceWithVatKurus > 0) ...[
                    const Divider(height: 18),
                    Builder(
                      builder: (_) {
                        final sell = p.sellingPriceWithVatKurus;
                        final profitKurus = sell - lastPrice;
                        final pct = Money.profitPercent(lastPrice, sell);
                        return Row(
                          children: [
                            _stat(
                              theme,
                              'Güncel Satış',
                              '${Money.format(sell, withSymbol: true)}$unitSuffix',
                            ),
                            if (pct != null)
                              Expanded(
                                flex: 2,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('Güncel Kâr Oranı', style: theme.textTheme.labelSmall),
                                    Text(
                                      '${profitKurus > 0 ? '+' : ''}${Money.format(profitKurus, withSymbol: true)}'
                                      '$unitSuffix (${Money.formatProfitPercent(pct)})',
                                      style: theme.textTheme.titleSmall?.copyWith(
                                        color: profitKurus >= 0
                                            ? Colors.green
                                            : theme.colorScheme.error,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Alış Fiyatı Grafiği (KDV Dahil)', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 210,
                    width: double.infinity,
                    child: CustomPaint(
                      painter: _PriceChartPainter(
                        points: _history,
                        lineColor: theme.colorScheme.primary,
                        gridColor: theme.colorScheme.outlineVariant,
                        textColor: theme.colorScheme.onSurfaceVariant,
                        dotFill: theme.colorScheme.surface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Text('Geçmiş Alış Fiyatları', style: theme.textTheme.titleMedium),
          ),
          for (var i = 0; i < reversed.length; i++) _buildHistoryTile(theme, reversed, i, unitSuffix),
        ],
      ),
    );
  }

  Widget _buildHistoryTile(
    ThemeData theme,
    List<PurchaseHistoryPoint> reversed,
    int index,
    String unitSuffix,
  ) {
    final item = reversed[index];
    final prev = index + 1 < reversed.length ? reversed[index + 1] : null;
    final delta = prev == null ? null : item.unitPriceKurus - prev.unitPriceKurus;

    return Card(
      child: ListTile(
        title: Text(
          '${DateFormat('dd.MM.yyyy').format(item.date)}  •  ${item.supplierName}',
        ),
        subtitle: Text(
          '${item.docType.label}'
          '${item.receiptNo == null ? '' : ' #${item.receiptNo}'}'
          '  •  ${ScaleBarcode.formatQuantity(item.quantity, isWeighted: item.isWeighted)}',
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              '${Money.format(item.unitPriceKurus, withSymbol: true)}$unitSuffix',
              style: theme.textTheme.titleSmall,
            ),
            if (delta != null && delta != 0)
              Text(
                '${delta > 0 ? '+' : ''}${Money.format(delta, withSymbol: true)}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: delta > 0 ? theme.colorScheme.error : Colors.green,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _stat(ThemeData theme, String label, String value) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.labelSmall),
            Text(value, style: theme.textTheme.titleSmall),
          ],
        ),
      );
}

class _PriceChartPainter extends CustomPainter {
  const _PriceChartPainter({
    required this.points,
    required this.lineColor,
    required this.gridColor,
    required this.textColor,
    required this.dotFill,
  });

  final List<PurchaseHistoryPoint> points;
  final Color lineColor;
  final Color gridColor;
  final Color textColor;
  final Color dotFill;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;

    const leftPad = 56.0;
    const rightPad = 18.0;
    const topPad = 18.0;
    const bottomPad = 26.0;

    final chartW = (size.width - leftPad - rightPad).clamp(10.0, size.width);
    final chartH = (size.height - topPad - bottomPad).clamp(10.0, size.height);

    final prices = points.map((e) => e.unitPriceKurus).toList();
    final rawMin = prices.reduce(math.min);
    final rawMax = prices.reduce(math.max);
    final span = rawMax - rawMin;
    final padY = span == 0 ? math.max(100, (rawMax * 0.1).round()) : (span * 0.15).round();
    final minY = math.max(0, rawMin - padY);
    final maxY = rawMax + padY;
    final rangeY = math.max(1, maxY - minY);

    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.45)
      ..strokeWidth = 1;

    // 3 yatay kılavuz çizgisi ve Y ekseni etiketleri
    for (var i = 0; i <= 2; i++) {
      final frac = i / 2;
      final y = topPad + chartH * (1 - frac);
      canvas.drawLine(Offset(leftPad, y), Offset(leftPad + chartW, y), gridPaint);
      final valKurus = (minY + rangeY * frac).round();
      _drawText(
        canvas,
        Money.format(valKurus),
        Offset(0, y - 7),
        maxWidth: leftPad - 6,
        align: TextAlign.right,
      );
    }

    final coords = <Offset>[];
    for (var i = 0; i < points.length; i++) {
      final x = points.length == 1
          ? leftPad + chartW / 2
          : leftPad + (chartW * i) / (points.length - 1);
      final normY = (points[i].unitPriceKurus - minY) / rangeY;
      final y = topPad + chartH * (1 - normY);
      coords.add(Offset(x, y));
    }

    // Alan dolgusu + çizgi
    if (coords.length > 1) {
      final areaPath = Path()..moveTo(coords.first.dx, topPad + chartH);
      for (final c in coords) {
        areaPath.lineTo(c.dx, c.dy);
      }
      areaPath
        ..lineTo(coords.last.dx, topPad + chartH)
        ..close();
      canvas.drawPath(areaPath, Paint()..color = lineColor.withValues(alpha: 0.14));

      final linePath = Path()..moveTo(coords.first.dx, coords.first.dy);
      for (var i = 1; i < coords.length; i++) {
        linePath.lineTo(coords[i].dx, coords[i].dy);
      }
      canvas.drawPath(
        linePath,
        Paint()
          ..color = lineColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // Noktalar ve tarih/fiyat etiketleri
    final df = DateFormat('dd.MM');
    final dotStroke = Paint()
      ..color = lineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    final dotFillPaint = Paint()..color = dotFill;

    final labelStep = points.length <= 5 ? 1 : (points.length / 4).ceil();
    for (var i = 0; i < coords.length; i++) {
      final c = coords[i];
      canvas.drawCircle(c, 4.5, dotFillPaint);
      canvas.drawCircle(c, 4.5, dotStroke);

      final isEdge = i == 0 || i == coords.length - 1;
      if (isEdge || i % labelStep == 0) {
        _drawText(
          canvas,
          df.format(points[i].date),
          Offset(c.dx - 22, topPad + chartH + 6),
          maxWidth: 44,
          align: TextAlign.center,
        );
      }
      if (points.length <= 6 || isEdge) {
        _drawText(
          canvas,
          Money.format(points[i].unitPriceKurus),
          Offset(c.dx - 28, c.dy - 18),
          maxWidth: 56,
          align: TextAlign.center,
        );
      }
    }
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset offset, {
    required double maxWidth,
    TextAlign align = TextAlign.left,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: textColor, fontSize: 10),
      ),
      textAlign: align,
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(minWidth: maxWidth, maxWidth: maxWidth);
    tp.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(covariant _PriceChartPainter oldDelegate) =>
      oldDelegate.points != points || oldDelegate.lineColor != lineColor;
}
