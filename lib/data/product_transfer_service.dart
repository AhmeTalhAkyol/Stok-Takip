import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../core/csv_codec.dart';
import '../core/money.dart';
import '../core/text_fold.dart';
import '../core/trusted_clock.dart';
import '../domain/models.dart';
import 'app_database.dart';

enum ImportConflictMode { skipExisting, updateExisting }

/// Tek bir sayfa için sütun eşleştirme ayarları (-1 = kullanılmıyor).
class SheetColumnMapping {
  const SheetColumnMapping({
    this.barcodeIdx = -1,
    this.nameIdx = -1,
    this.brandIdx = -1,
    this.sizeIdx = -1,
    this.sellingPriceIdx = -1,
    this.purchasePriceIdx = -1,
    this.vatIdx = -1,
    this.stockIdx = -1,
    this.packIdx = -1,
    this.weightedIdx = -1,
    this.sellingPriceIncludesVat = false,
    this.purchasePriceIncludesVat = false,
  });

  final int barcodeIdx;
  final int nameIdx;
  final int brandIdx;
  final int sizeIdx;
  final int sellingPriceIdx;
  final int purchasePriceIdx;
  final int vatIdx;
  final int stockIdx;
  final int packIdx;
  final int weightedIdx;
  final bool sellingPriceIncludesVat;
  final bool purchasePriceIncludesVat;

  bool get isValid => barcodeIdx >= 0 && nameIdx >= 0;

  SheetColumnMapping copyWith({
    int? barcodeIdx,
    int? nameIdx,
    int? brandIdx,
    int? sizeIdx,
    int? sellingPriceIdx,
    int? purchasePriceIdx,
    int? vatIdx,
    int? stockIdx,
    int? packIdx,
    int? weightedIdx,
    bool? sellingPriceIncludesVat,
    bool? purchasePriceIncludesVat,
  }) =>
      SheetColumnMapping(
        barcodeIdx: barcodeIdx ?? this.barcodeIdx,
        nameIdx: nameIdx ?? this.nameIdx,
        brandIdx: brandIdx ?? this.brandIdx,
        sizeIdx: sizeIdx ?? this.sizeIdx,
        sellingPriceIdx: sellingPriceIdx ?? this.sellingPriceIdx,
        purchasePriceIdx: purchasePriceIdx ?? this.purchasePriceIdx,
        vatIdx: vatIdx ?? this.vatIdx,
        stockIdx: stockIdx ?? this.stockIdx,
        packIdx: packIdx ?? this.packIdx,
        weightedIdx: weightedIdx ?? this.weightedIdx,
        sellingPriceIncludesVat: sellingPriceIncludesVat ?? this.sellingPriceIncludesVat,
        purchasePriceIncludesVat: purchasePriceIncludesVat ?? this.purchasePriceIncludesVat,
      );
}

/// Dosyadan okunan ham sayfa + otomatik algılanan başlık satırı ve sütun eşleştirmesi.
class ParsedImportSheet {
  const ParsedImportSheet({
    required this.name,
    required this.rows,
    required this.headerRowIndex,
    required this.dataStartRowIndex,
    required this.headers,
    required this.suggestedMapping,
  });

  final String name;
  final List<List<String>> rows;
  final int headerRowIndex;
  final int dataStartRowIndex;
  final List<String> headers;
  final SheetColumnMapping suggestedMapping;
}

/// CSV veya çok sayfalı Excel dosyasının incelenmiş hali.
class SpreadsheetInspection {
  const SpreadsheetInspection({
    required this.sheets,
    required this.skippedSheets,
  });

  final List<ParsedImportSheet> sheets;
  final List<String> skippedSheets;
}

class ProductImportPlan {
  const ProductImportPlan({
    required this.products,
    required this.errors,
    this.hasSellingPriceColumn = false,
    this.hasPurchasePriceColumn = false,
    this.hasPackSizeColumn = false,
    this.hasVatColumn = false,
    this.hasWeightedColumn = false,
  });

  final List<Product> products;
  final List<String> errors;
  final bool hasSellingPriceColumn;
  final bool hasPurchasePriceColumn;
  final bool hasPackSizeColumn;
  final bool hasVatColumn;
  final bool hasWeightedColumn;
}

class ProductImportPreview {
  const ProductImportPreview({
    required this.plan,
    required this.newCount,
    required this.existingCount,
  });

  final ProductImportPlan plan;
  final int newCount;
  final int existingCount;
}

class ProductImportSummary {
  const ProductImportSummary({
    required this.inserted,
    required this.updated,
    required this.skipped,
  });

  final int inserted;
  final int updated;
  final int skipped;
}

class BackupRestoreSummary {
  const BackupRestoreSummary({
    required this.products,
    required this.receipts,
    required this.stockEntries,
    this.sales = 0,
    this.saleItems = 0,
    this.expenses = 0,
  });

  final int products;
  final int receipts;
  final int stockEntries;
  final int sales;
  final int saleItems;
  final int expenses;
}

/// CSV/Excel toplu ürün aktarımı ve tam JSON yedekleme/geri yükleme servisi.
///
/// Marka/tedarikçi Excel dosyalarındaki çoklu sayfa, çok satırlı başlık,
/// tekrar eden ara başlıklar ve farklı sütun adlarını otomatik tanır;
/// ayrıca kullanıcının sütun eşleştirmesini özelleştirmesine izin verir.
class ProductTransferService {
  ProductTransferService(this._appDb);
  final AppDatabase _appDb;

  SpreadsheetInspection inspectCsvBytes(Uint8List bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    final rows = CsvCodec.decode(text);
    if (rows.isEmpty) {
      return const SpreadsheetInspection(sheets: [], skippedSheets: []);
    }
    return SpreadsheetInspection(
      sheets: [_inspectSheet('CSV', rows)],
      skippedSheets: const [],
    );
  }

  SpreadsheetInspection inspectExcelBytes(Uint8List bytes) {
    final excel = Excel.decodeBytes(bytes);
    if (excel.tables.isEmpty) {
      return const SpreadsheetInspection(sheets: [], skippedSheets: []);
    }
    final validSheets = <ParsedImportSheet>[];
    final fallbackSheets = <ParsedImportSheet>[];
    final skipped = <String>[];

    for (final entry in excel.tables.entries) {
      final rows = <List<String>>[];
      for (final rawRow in entry.value.rows) {
        final row = rawRow.map(_cellToString).toList();
        if (row.any((c) => c.trim().isNotEmpty)) {
          rows.add(row);
        }
      }
      if (rows.isEmpty) {
        skipped.add(entry.key);
        continue;
      }
      final parsed = _inspectSheet(entry.key, rows);
      if (parsed.suggestedMapping.isValid) {
        validSheets.add(parsed);
      } else {
        fallbackSheets.add(parsed);
        skipped.add(entry.key);
      }
    }

    // Hiçbir sayfada otomatik barkod/ad bulunamadıysa ilk dolu sayfayı manuel eşleştirme için sun.
    if (validSheets.isEmpty && fallbackSheets.isNotEmpty) {
      return SpreadsheetInspection(
        sheets: [fallbackSheets.first],
        skippedSheets: fallbackSheets.skip(1).map((s) => s.name).toList(),
      );
    }

    return SpreadsheetInspection(sheets: validSheets, skippedSheets: skipped);
  }

  ProductImportPlan parseCsvBytes(Uint8List bytes) {
    final inspection = inspectCsvBytes(bytes);
    if (inspection.sheets.isEmpty) {
      return const ProductImportPlan(products: [], errors: ['Dosya boş.']);
    }
    return buildPlanFromInspection(inspection);
  }

  ProductImportPlan parseExcelBytes(Uint8List bytes) {
    final inspection = inspectExcelBytes(bytes);
    if (inspection.sheets.isEmpty) {
      return const ProductImportPlan(products: [], errors: ['Excel dosyasında sayfa bulunamadı.']);
    }
    return buildPlanFromInspection(inspection);
  }

  /// İncelenen tüm sayfalardan (isteğe bağlı özel eşleştirme veya global KDV ayarıyla)
  /// tek bir [ProductImportPlan] üretir.
  ProductImportPlan buildPlanFromInspection(
    SpreadsheetInspection inspection, {
    SheetColumnMapping? singleSheetOverride,
    bool? sellingPriceIncludesVatOverride,
    bool? purchasePriceIncludesVatOverride,
    bool includeBrandPrefix = true,
    bool includeSizeSuffix = true,
  }) {
    final byBarcode = <String, Product>{};
    final errors = <String>[];
    var hasSelling = false;
    var hasPurchase = false;
    var hasPack = false;
    var hasVat = false;
    var hasWeighted = false;

    for (var i = 0; i < inspection.sheets.length; i++) {
      final sheet = inspection.sheets[i];
      var mapping = (singleSheetOverride != null && inspection.sheets.length == 1)
          ? singleSheetOverride
          : sheet.suggestedMapping;
      if (sellingPriceIncludesVatOverride != null) {
        mapping = mapping.copyWith(sellingPriceIncludesVat: sellingPriceIncludesVatOverride);
      }
      if (purchasePriceIncludesVatOverride != null) {
        mapping = mapping.copyWith(purchasePriceIncludesVat: purchasePriceIncludesVatOverride);
      }
      if (!includeBrandPrefix) mapping = mapping.copyWith(brandIdx: -1);
      if (!includeSizeSuffix) mapping = mapping.copyWith(sizeIdx: -1);

      final plan = parseSheetWithMapping(sheet, mapping);
      if (plan.hasSellingPriceColumn) hasSelling = true;
      if (plan.hasPurchasePriceColumn) hasPurchase = true;
      if (plan.hasPackSizeColumn) hasPack = true;
      if (plan.hasVatColumn) hasVat = true;
      if (plan.hasWeightedColumn) hasWeighted = true;
      for (final p in plan.products) {
        byBarcode[p.barcode] = p;
      }
      errors.addAll(plan.errors);
    }

    return ProductImportPlan(
      products: byBarcode.values.toList(),
      errors: errors,
      hasSellingPriceColumn: hasSelling,
      hasPurchasePriceColumn: hasPurchase,
      hasPackSizeColumn: hasPack,
      hasVatColumn: hasVat,
      hasWeightedColumn: hasWeighted,
    );
  }

  ProductImportPlan parseSheetWithMapping(
    ParsedImportSheet sheet,
    SheetColumnMapping m,
  ) {
    if (!m.isValid) {
      return const ProductImportPlan(
        products: [],
        errors: [
          'Başlık satırında en az "barkod" ve "ad" (veya "urun_adi") sütunları bulunmalı.',
        ],
      );
    }

    final foldedHeaders = sheet.headers.map((h) => foldForSearch(h)).toList();
    final priceIsKurus = m.sellingPriceIdx >= 0 &&
        m.sellingPriceIdx < foldedHeaders.length &&
        foldedHeaders[m.sellingPriceIdx].contains('kurus');
    final purchaseIsKurus = m.purchasePriceIdx >= 0 &&
        m.purchasePriceIdx < foldedHeaders.length &&
        foldedHeaders[m.purchasePriceIdx].contains('kurus');

    final byBarcode = <String, Product>{};
    final errors = <String>[];

    String cell(List<String> row, int idx) =>
        (idx >= 0 && idx < row.length) ? row[idx].trim() : '';

    for (var r = sheet.dataStartRowIndex; r < sheet.rows.length; r++) {
      final row = sheet.rows[r];
      final lineNo = r + 1;
      final barcode = cell(row, m.barcodeIdx);
      final rawName = cell(row, m.nameIdx).replaceAll(RegExp(r'\s+'), ' ').trim();

      if (barcode.isEmpty && rawName.isEmpty) continue;
      // Tekrar eden ara başlıklar, #VALUE! satırları ve kategori şeritlerini sessizce atla.
      if (_isSkippableBannerOrHeader(barcode, rawName)) continue;

      if (barcode.isEmpty) {
        errors.add('${sheet.name} Satır $lineNo: Barkod boş.');
        continue;
      }
      if (rawName.isEmpty) {
        errors.add('${sheet.name} Satır $lineNo ($barcode): Ürün adı boş.');
        continue;
      }

      // İsteğe bağlı Marka öneki ve Gramaj/Boyut soneki ekle.
      var name = rawName;
      final brand = cell(row, m.brandIdx).replaceAll(RegExp(r'\s+'), ' ').trim();
      if (brand.isNotEmpty && !foldForSearch(name).startsWith(foldForSearch(brand))) {
        name = '$brand $name';
      }
      final size = cell(row, m.sizeIdx).replaceAll(RegExp(r'\s+'), ' ').trim();
      if (size.isNotEmpty && !foldForSearch(name).contains(foldForSearch(size))) {
        final sizeHeader = (m.sizeIdx >= 0 && m.sizeIdx < sheet.headers.length)
            ? sheet.headers[m.sizeIdx]
            : '';
        final formattedSize = _formatSizeSuffix(
          size: size,
          sizeHeader: sizeHeader,
          productName: name,
          sheetName: sheet.name,
        );
        name = '$name $formattedSize';
      }

      var vatRate = 1;
      final vatRaw = cell(row, m.vatIdx);
      if (vatRaw.isNotEmpty) {
        final parsedVat = _parseVatRate(vatRaw);
        if (parsedVat == null) {
          errors.add(
            '${sheet.name} Satır $lineNo ($barcode): Geçersiz KDV oranı "$vatRaw" '
            '(${Product.supportedVatRates.join(", ")} olmalı).',
          );
          continue;
        }
        vatRate = parsedVat;
      }

      var purchaseKurus = 0;
      final purchaseRaw = cell(row, m.purchasePriceIdx);
      if (purchaseRaw.isNotEmpty && !purchaseRaw.startsWith('=')) {
        final parsed = purchaseIsKurus
            ? int.tryParse(purchaseRaw)
            : _parsePriceToKurus(purchaseRaw);
        if (parsed == null || parsed < 0) {
          errors.add('${sheet.name} Satır $lineNo ($barcode): Geçersiz alış fiyatı "$purchaseRaw".');
          continue;
        }
        purchaseKurus = m.purchasePriceIncludesVat
            ? Money.netFromGross(parsed, vatRate)
            : parsed;
      }

      var sellingKurus = 0;
      final priceRaw = cell(row, m.sellingPriceIdx);
      if (priceRaw.isNotEmpty && !priceRaw.startsWith('=')) {
        final parsed = priceIsKurus
            ? int.tryParse(priceRaw)
            : _parsePriceToKurus(priceRaw);
        if (parsed == null || parsed < 0) {
          errors.add('${sheet.name} Satır $lineNo ($barcode): Geçersiz satış fiyatı "$priceRaw".');
          continue;
        }
        sellingKurus = m.sellingPriceIncludesVat
            ? Money.netFromGross(parsed, vatRate)
            : parsed;
      }

      var stock = 0;
      final stockRaw = cell(row, m.stockIdx);
      if (stockRaw.isNotEmpty) {
        final parsed = int.tryParse(stockRaw);
        if (parsed == null) {
          errors.add('${sheet.name} Satır $lineNo ($barcode): Geçersiz stok "$stockRaw".');
          continue;
        }
        stock = parsed;
      }

      int? packSize;
      final packRaw = cell(row, m.packIdx);
      if (packRaw.isNotEmpty) {
        final parsed = int.tryParse(packRaw);
        if (parsed == null || parsed <= 0) {
          errors.add('${sheet.name} Satır $lineNo ($barcode): Geçersiz koli içi "$packRaw".');
          continue;
        }
        packSize = parsed;
      }

      var isWeighted = false;
      final weightedRaw = cell(row, m.weightedIdx);
      if (weightedRaw.isNotEmpty) {
        final parsedWeighted = _parseBool(weightedRaw);
        if (parsedWeighted == null) {
          errors.add('${sheet.name} Satır $lineNo ($barcode): Geçersiz kiloluk değeri "$weightedRaw".');
          continue;
        }
        isWeighted = parsedWeighted;
      }

      byBarcode[barcode] = Product(
        barcode: barcode,
        name: name,
        sellingPriceKurus: sellingKurus,
        purchasePriceKurus: purchaseKurus,
        currentStock: stock,
        packSize: packSize,
        vatRate: vatRate,
        isWeighted: isWeighted,
      );
    }

    return ProductImportPlan(
      products: byBarcode.values.toList(),
      errors: errors,
      hasSellingPriceColumn: m.sellingPriceIdx >= 0,
      hasPurchasePriceColumn: m.purchasePriceIdx >= 0,
      hasPackSizeColumn: m.packIdx >= 0,
      hasVatColumn: m.vatIdx >= 0,
      hasWeightedColumn: m.weightedIdx >= 0,
    );
  }

  static ParsedImportSheet _inspectSheet(String sheetName, List<List<String>> rows) {
    final maxCols = rows.fold<int>(0, (m, r) => r.length > m ? r.length : m);
    final scanLimit = rows.length < 25 ? rows.length : 25;

    var bestRow = 0;
    var bestScore = -1;

    for (var r = 0; r < scanLimit; r++) {
      final row = rows[r];
      var hasBarcodeHeader = false;
      var hasNameHeader = false;
      var score = 0;
      for (final raw in row) {
        final f = _normHeader(raw);
        if (f.isEmpty) continue;
        if (_matchesAny(f, const ['urun barkodu', 'barkodu', 'barkod', 'barcode', 'ean', 'urun kodu'])) {
          hasBarcodeHeader = true;
          score += 10;
        } else if (_matchesAny(f, const ['urun adi', 'urun', 'malzeme', 'stok adi', 'name', 'isim', 'ad'])) {
          hasNameHeader = true;
          score += 8;
        } else if (_matchesAny(f, const ['fiyat', 'price', 'kdv', 'vat', 'koli', 'marka', 'perakende', 'toptan', 'stok'])) {
          score += 3;
        }
      }
      if (hasBarcodeHeader && hasNameHeader && score > bestScore) {
        bestScore = score;
        bestRow = r;
      }
    }

    // Çok satırlı başlıkları (üstteki/alttaki başlık devam satırlarını) birleştir.
    var topHeaderRow = bestRow;
    var bottomHeaderRow = bestRow;
    if (bestScore >= 18) {
      if (bestRow > 0 && _looksLikeHeaderContinuation(rows[bestRow - 1])) {
        topHeaderRow = bestRow - 1;
      }
      if (bestRow + 1 < rows.length && _looksLikeHeaderContinuation(rows[bestRow + 1])) {
        bottomHeaderRow = bestRow + 1;
      }
    }

    final mergedHeaders = List<String>.generate(maxCols, (col) {
      final parts = <String>[];
      for (var r = topHeaderRow; r <= bottomHeaderRow; r++) {
        if (col < rows[r].length) {
          final v = rows[r][col].replaceAll(RegExp(r'\s+'), ' ').trim();
          if (v.isNotEmpty) parts.add(v);
        }
      }
      return parts.join(' ').trim();
    });

    final dataStart = bottomHeaderRow + 1;
    final mapping = _guessMapping(mergedHeaders, rows, dataStart);

    return ParsedImportSheet(
      name: sheetName,
      rows: rows,
      headerRowIndex: bestRow,
      dataStartRowIndex: dataStart,
      headers: mergedHeaders,
      suggestedMapping: mapping,
    );
  }

  static bool _looksLikeHeaderContinuation(List<String> row) {
    var nonEmpty = 0;
    var shortTextCount = 0;
    for (final raw in row) {
      final v = raw.trim();
      if (v.isEmpty) continue;
      nonEmpty++;
      // Barkod (7+ haneli sayı) veya #VALUE! veya uzun açıklama içeriyorsa başlık devamı değildir.
      if (v.startsWith('#') || RegExp(r'\d{7,}').hasMatch(v)) return false;
      if (RegExp(r'^\d+([.,]\d+)?%?$').hasMatch(v)) return false;
      if (v.length <= 24) shortTextCount++;
    }
    return nonEmpty >= 2 && shortTextCount == nonEmpty;
  }

  static SheetColumnMapping _guessMapping(
    List<String> headers,
    List<List<String>> rows,
    int dataStart,
  ) {
    final norm = headers.map(_normHeader).toList();

    bool isFormulaColumn(int col) {
      var checked = 0;
      var formulas = 0;
      for (var r = dataStart; r < rows.length && checked < 8; r++) {
        if (col >= rows[r].length) continue;
        final v = rows[r][col].trim();
        if (v.isEmpty) continue;
        checked++;
        if (v.startsWith('=')) formulas++;
      }
      return checked > 0 && formulas * 2 >= checked;
    }

    int findCol(List<String> exactOrContains, {Set<int> exclude = const {}, bool avoidFormulas = false}) {
      // Önce tam eşleşme, sonra içeren eşleşme ara.
      final candidates = <int>[];
      for (final alias in exactOrContains) {
        for (var i = 0; i < norm.length; i++) {
          if (exclude.contains(i)) continue;
          if (norm[i] == alias && !candidates.contains(i)) candidates.add(i);
        }
        for (var i = 0; i < norm.length; i++) {
          if (exclude.contains(i)) continue;
          if (norm[i].contains(alias) && !candidates.contains(i)) candidates.add(i);
        }
      }
      if (candidates.isEmpty) return -1;
      if (avoidFormulas) {
        for (final c in candidates) {
          if (!isFormulaColumn(c)) return c;
        }
      }
      return candidates.first;
    }

    final barcodeIdx = findCol(const [
      'urun barkodu',
      'barkodu',
      'barkod',
      'barcode',
      'ean',
      'urun kodu',
      'kod',
      'code',
    ]);
    final used = <int>{if (barcodeIdx >= 0) barcodeIdx};

    final nameIdx = findCol(
      const ['urun adi', 'urun', 'malzeme', 'stok adi', 'name', 'isim', 'ad', 'aciklama'],
      exclude: used,
    );
    if (nameIdx >= 0) used.add(nameIdx);

    final brandIdx = findCol(const ['marka', 'brand'], exclude: used);
    if (brandIdx >= 0) used.add(brandIdx);

    final sizeIdx = findCol(const ['gr ml', 'miktar', 'gramaj', 'boyut', 'hacim'], exclude: used);
    if (sizeIdx >= 0) used.add(sizeIdx);

    final packIdx = findCol(const ['koli ici', 'pack size', 'koli', 'paket', 'pack'], exclude: used);
    if (packIdx >= 0) used.add(packIdx);

    final vatIdx = findCol(const ['kdv orani', 'kdv', 'vat rate', 'vat'], exclude: used);
    if (vatIdx >= 0) used.add(vatIdx);

    final sellingPriceIdx = findCol(
      const [
        'satis fiyati',
        'onerilen perakende',
        'perakende fiyati',
        'perakende',
        'psf',
        'selling price',
        'satis',
      ],
      exclude: used,
      avoidFormulas: true,
    );
    if (sellingPriceIdx >= 0) used.add(sellingPriceIdx);

    final purchasePriceIdx = findCol(
      const [
        'alis fiyati',
        'purchase price',
        'kdv haric toptan',
        'kdv dahil toptan',
        'toptan fiyati',
        'toptan',
        'maliyet',
        'alis',
        'fiyati',
        'fiyat',
        'price',
      ],
      exclude: used,
      avoidFormulas: true,
    );
    if (purchasePriceIdx >= 0) used.add(purchasePriceIdx);

    // Eğer satış fiyatı bulunamadı ama sadece tek bir "fiyat/price" sütunu varsa onu satış yap.
    var finalSell = sellingPriceIdx;
    var finalPurchase = purchasePriceIdx;
    if (finalSell == -1 && finalPurchase >= 0) {
      final h = norm[finalPurchase];
      if (!h.contains('alis') && !h.contains('toptan') && !h.contains('maliyet')) {
        finalSell = finalPurchase;
        finalPurchase = -1;
      }
    }

    final stockIdx = findCol(
      const ['mevcut stok', 'current stock', 'stok', 'stock'],
      exclude: used,
    );
    if (stockIdx >= 0) used.add(stockIdx);

    final weightedIdx = findCol(
      const ['kiloluk', 'tartili', 'terazi', 'is weighted', 'weighted'],
      exclude: used,
    );

    final sellHeader = finalSell >= 0 ? norm[finalSell] : '';
    final purchaseHeader = finalPurchase >= 0 ? norm[finalPurchase] : '';

    return SheetColumnMapping(
      barcodeIdx: barcodeIdx,
      nameIdx: nameIdx,
      brandIdx: brandIdx,
      sizeIdx: sizeIdx,
      sellingPriceIdx: finalSell,
      purchasePriceIdx: finalPurchase,
      vatIdx: vatIdx,
      stockIdx: stockIdx,
      packIdx: packIdx,
      weightedIdx: weightedIdx,
      sellingPriceIncludesVat:
          sellHeader.contains('perakende') || sellHeader.contains('kdv dahil'),
      purchasePriceIncludesVat: purchaseHeader.contains('kdv dahil'),
    );
  }

  static bool _isSkippableBannerOrHeader(String barcode, String name) {
    if (barcode.startsWith('#') || name.startsWith('#')) return true;
    final fb = _normHeader(barcode);
    final fn = _normHeader(name);
    if (fb == 'barkod' || fb == 'barkodu' || fb == 'urun barkodu' || fb == 'barcode') return true;
    if (fn == 'urun' || fn == 'urun adi' || fn == 'name') return true;
    // Çok satırlı başlığın alt/üst kalıntı satırı (barkod boş, isim "Fiyatı" veya boş)
    if (barcode.isEmpty && (fn.isEmpty || fn == 'fiyati' || fn == 'adet' || fn == 'ml gr')) {
      return true;
    }
    return false;
  }

  static String _formatSizeSuffix({
    required String size,
    required String sizeHeader,
    required String productName,
    required String sheetName,
  }) {
    // Zaten birim içeriyorsa (ör. "200 ML", "500 GR", "30 ADET") olduğu gibi bırak.
    if (!RegExp(r'^\d+([.,]\d+)?$').hasMatch(size)) return size;
    final h = _normHeader(sizeHeader);
    final hasMl = h.contains('ml');
    final hasGr = h.contains('gr');
    if (hasMl && !hasGr) return '$size ml';
    if (hasGr && !hasMl) return '$size gr';
    if (hasMl && hasGr) {
      final ctx = '${_normHeader(sheetName)} ${_normHeader(productName)}';
      if (ctx.contains('sase') || ctx.contains('kapsul') || ctx.contains('tablet')) {
        return '$size adet';
      }
      if (ctx.contains('sabun') ||
          ctx.contains('toz') ||
          ctx.contains('powder') ||
          ctx.contains('ozu') ||
          ctx.contains('pekmez') ||
          ctx.contains('macun') ||
          ctx.contains('tuz') ||
          ctx.contains('kahve')) {
        return '$size gr';
      }
      return '$size ml';
    }
    return size;
  }

  static String _normHeader(String raw) => foldForSearch(raw)
      .replaceAll(RegExp(r'[\n\r\t_\-/()]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static bool _matchesAny(String value, List<String> aliases) {
    for (final a in aliases) {
      if (value == a || value.contains(a)) return true;
    }
    return false;
  }

  static int? _parsePriceToKurus(String raw) {
    final cleaned = raw
        .replaceAll('₺', '')
        .replaceAll('TL', '')
        .replaceAll('tl', '')
        .replaceAll('*', '')
        .trim();
    return Money.parseToKurus(cleaned);
  }

  static String _cellToString(Data? data) {
    final v = data?.value;
    if (v == null) return '';
    return switch (v) {
      TextCellValue(:final value) => value.text ?? '',
      IntCellValue(:final value) => value.toString(),
      DoubleCellValue(:final value) =>
        value == value.truncateToDouble() ? value.toInt().toString() : value.toString(),
      BoolCellValue(:final value) => value ? '1' : '0',
      FormulaCellValue(:final formula) => formula.startsWith('=') ? formula : '=$formula',
      DateCellValue() => v.asDateTimeLocal().toIso8601String(),
      DateTimeCellValue() => v.asDateTimeLocal().toIso8601String(),
      TimeCellValue() => v.toString(),
    };
  }

  /// "1", "%20", "20%", "10", "0", "0,20" (Excel yüzde biçimi) -> desteklenen KDV oranı.
  static int? _parseVatRate(String raw) {
    final cleaned = raw.trim().replaceAll('%', '').replaceAll(' ', '').replaceAll(',', '.');
    if (cleaned.isEmpty) return null;
    int? rate = int.tryParse(cleaned);
    if (rate == null) {
      final d = double.tryParse(cleaned);
      if (d == null) return null;
      // Excel yüzde hücresi 0.01, 0.1 veya 0.2 şeklinde gelebilir.
      if (d > 0 && d < 1) {
        final pct = (d * 100).round();
        if ((d * 100 - pct).abs() < 1e-6) rate = pct;
      } else if (d == d.truncateToDouble()) {
        rate = d.toInt();
      }
    }
    if (rate == null || !Product.supportedVatRates.contains(rate)) return null;
    return rate;
  }

  static bool? _parseBool(String raw) {
    final f = foldForSearch(raw.trim());
    if (f == '1' || f == 'true' || f == 'evet' || f == 'kg' || f == 'kiloluk' || f == 'tartili') {
      return true;
    }
    if (f == '0' || f == 'false' || f == 'hayir' || f == 'adet' || f == 'ad') {
      return false;
    }
    return null;
  }

  Future<ProductImportPreview> previewImport(ProductImportPlan plan) async {
    final rows = await _appDb.db.query('products', columns: ['barcode']);
    final existing = rows.map((r) => r['barcode'] as String).toSet();
    var newCount = 0;
    var existingCount = 0;
    for (final p in plan.products) {
      if (existing.contains(p.barcode)) {
        existingCount++;
      } else {
        newCount++;
      }
    }
    return ProductImportPreview(
      plan: plan,
      newCount: newCount,
      existingCount: existingCount,
    );
  }

  /// Geçerli ürünleri tek SQLite transaction içinde kaydeder.
  Future<ProductImportSummary> applyImport(
    ProductImportPlan plan, {
    required ImportConflictMode conflictMode,
  }) async {
    var inserted = 0;
    var updated = 0;
    var skipped = 0;

    await _appDb.db.transaction((txn) async {
      final existingRows = await txn.query('products', columns: ['barcode']);
      final existing = existingRows.map((r) => r['barcode'] as String).toSet();

      const uuid = Uuid();
      final nowIso = TrustedClock.now().toIso8601String();
      final nowUtcIso = TrustedClock.now().toUtc().toIso8601String();
      for (final p in plan.products) {
        if (!existing.contains(p.barcode)) {
          await txn.insert(
            'products',
            {
              ...p.toMap(),
              'updated_at': nowUtcIso,
              'is_dirty': 1,
            },
            conflictAlgorithm: ConflictAlgorithm.abort,
          );
          // İçe aktarılan açılış stoğu Supabase senkronizasyonunda kaybolmasın diye
          // stock_adjustments hareketi olarak da kaydedilir.
          if (p.currentStock != 0) {
            await txn.insert('stock_adjustments', {
              'id': uuid.v4(),
              'barcode': p.barcode,
              'delta': p.currentStock,
              'reason': 'import',
              'created_at': nowIso,
            });
          }
          existing.add(p.barcode);
          inserted++;
        } else if (conflictMode == ImportConflictMode.skipExisting) {
          skipped++;
        } else {
          // Mevcut ürünün stoğu korunur; yalnızca dosyada bulunan sütunlar güncellenir.
          final updates = <String, Object?>{
            'name': p.name,
            if (plan.hasSellingPriceColumn) 'selling_price_kurus': p.sellingPriceKurus,
            if (plan.hasPurchasePriceColumn) 'purchase_price_kurus': p.purchasePriceKurus,
            if (plan.hasPackSizeColumn) 'pack_size': p.packSize,
            'is_active': 1,
            if (plan.hasVatColumn) 'vat_rate': p.vatRate,
            if (plan.hasWeightedColumn) 'is_weighted': p.isWeighted ? 1 : 0,
            'updated_at': nowUtcIso,
            'is_dirty': 1,
          };
          await txn.update(
            'products',
            updates,
            where: 'barcode = ?',
            whereArgs: [p.barcode],
          );
          updated++;
        }
      }
    });

    return ProductImportSummary(inserted: inserted, updated: updated, skipped: skipped);
  }

  /// Örnek içe aktarma CSV şablonu.
  Uint8List sampleCsvBytes() => CsvCodec.encodeBytes(const [
        ['barkod', 'urun_adi', 'satis_fiyati', 'alis_fiyati', 'kdv_orani', 'mevcut_stok', 'koli_ici', 'kiloluk'],
        ['0012345', 'Örnek Şeker 1 kg', '45,00', '38,00', '1', '10', '12', '0'],
        ['8690000000012', 'Örnek Şampuan 500ml', '100,00', '75,00', '20', '24', '12', '0'],
        ['2701402', 'Örnek Biber Salçası', '150,00', '120,00', '1', '5000', '', '1'],
      ]);

  /// Tüm ürünleri CSV olarak dışa aktarır.
  Future<Uint8List> exportProductsCsvBytes() async {
    final rows = await _appDb.db.query('products', orderBy: 'name COLLATE NOCASE');
    final table = <List<String>>[
      ['barkod', 'urun_adi', 'satis_fiyati', 'alis_fiyati', 'kdv_orani', 'mevcut_stok', 'koli_ici', 'kiloluk', 'aktif'],
      for (final m in rows)
        [
          m['barcode'] as String,
          m['name'] as String,
          Money.format(m['selling_price_kurus'] as int),
          Money.format((m['purchase_price_kurus'] as int?) ?? 0),
          '${(m['vat_rate'] as int?) ?? 1}',
          '${m['current_stock']}',
          m['pack_size']?.toString() ?? '',
          ((m['is_weighted'] as int?) ?? 0) == 1 ? '1' : '0',
          (m['is_active'] as int) == 1 ? '1' : '0',
        ],
    ];
    return CsvCodec.encodeBytes(table);
  }

  /// Tüm veritabanını (products, receipts, stock_entries, sales, sale_items,
  /// stock_adjustments, expenses) JSON olarak dışa aktarır.
  Future<Uint8List> exportBackupJsonBytes() async {
    final products = await _appDb.db.query('products', orderBy: 'barcode');
    final receipts = await _appDb.db.query('receipts', orderBy: 'receipt_date');
    final entries = await _appDb.db.query('stock_entries', orderBy: 'rowid');
    final sales = await _appDb.db.query('sales', orderBy: 'sale_date');
    final saleItems = await _appDb.db.query('sale_items', orderBy: 'rowid');
    final adjustments = await _appDb.db.query('stock_adjustments', orderBy: 'created_at');
    final expenses = await _appDb.db.query('expenses', orderBy: 'expense_date');
    final payload = {
      'version': 4,
      'exported_at': TrustedClock.now().toIso8601String(),
      'products': products,
      'receipts': receipts,
      'stock_entries': entries,
      'sales': sales,
      'sale_items': saleItems,
      'stock_adjustments': adjustments,
      'expenses': expenses,
    };
    return Uint8List.fromList(utf8.encode(const JsonEncoder.withIndent('  ').convert(payload)));
  }

  /// JSON yedeğini tek transaction içinde geri yükler (mevcut tabloları değiştirir).
  /// Hem v1 (satışsız) hem v2/v3/v4 (satışlı, stok düzeltmeli, giderli) yedek dosyalarıyla uyumludur.
  Future<BackupRestoreSummary> restoreBackupJsonBytes(Uint8List bytes) async {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Geçersiz yedek dosyası.');
    }
    final products = (decoded['products'] as List?)?.cast<Map<String, dynamic>>();
    final receipts = (decoded['receipts'] as List?)?.cast<Map<String, dynamic>>();
    final entries = (decoded['stock_entries'] as List?)?.cast<Map<String, dynamic>>();
    final sales = (decoded['sales'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    final saleItems = (decoded['sale_items'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    final adjustments =
        (decoded['stock_adjustments'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    final expenses = (decoded['expenses'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    if (products == null || receipts == null || entries == null) {
      throw const FormatException('Yedek dosyasında beklenen tablolar eksik.');
    }
    if (products.isEmpty &&
        receipts.isEmpty &&
        entries.isEmpty &&
        sales.isEmpty &&
        expenses.isEmpty) {
      throw const FormatException('Boş yedek dosyası ile mevcut veritabanı silinemez.');
    }

    final nowUtcIso = TrustedClock.now().toUtc().toIso8601String();
    await _appDb.db.transaction((txn) async {
      await txn.delete('expenses');
      await txn.delete('stock_adjustments');
      await txn.delete('sale_items');
      await txn.delete('sales');
      await txn.delete('stock_entries');
      await txn.delete('receipts');
      await txn.delete('products');

      // Geri yüklenen kayıtları is_dirty = 1 işaretle ki sonraki bulut senkronizasyonu
      // geri yüklenen verileri buluttaki eski kayıtlarla ezmesin.
      for (final p in products) {
        final row = Map<String, Object?>.from(p);
        row['updated_at'] ??= nowUtcIso;
        row['is_dirty'] = 1;
        await txn.insert('products', row);
      }
      for (final r in receipts) {
        final row = Map<String, Object?>.from(r);
        row['is_dirty'] = 1;
        await txn.insert('receipts', row);
      }
      for (final e in entries) {
        final row = Map<String, Object?>.from(e);
        row['is_dirty'] = 1;
        await txn.insert('stock_entries', row);
      }
      for (final s in sales) {
        final row = Map<String, Object?>.from(s);
        final fin = (row['final_total_kurus'] as num?)?.toInt() ?? 0;
        final method = (row['payment_method'] as String?) ?? 'cash';
        row['cash_amount_kurus'] ??= method == 'cash' ? fin : 0;
        row['card_amount_kurus'] ??= method == 'card' ? fin : 0;
        row['is_dirty'] = 1;
        await txn.insert('sales', row);
      }
      for (final si in saleItems) {
        final row = Map<String, Object?>.from(si);
        row['is_dirty'] = 1;
        await txn.insert('sale_items', row);
      }
      for (final a in adjustments) {
        await txn.insert('stock_adjustments', Map<String, Object?>.from(a));
      }
      for (final ex in expenses) {
        final row = Map<String, Object?>.from(ex);
        row['is_dirty'] = 1;
        await txn.insert('expenses', row);
      }
    });

    return BackupRestoreSummary(
      products: products.length,
      receipts: receipts.length,
      stockEntries: entries.length,
      sales: sales.length,
      saleItems: saleItems.length,
      expenses: expenses.length,
    );
  }
}
