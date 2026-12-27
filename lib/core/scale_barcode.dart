/// Terazi (EAN-13 ağırlık) barkodu çözücü ve gramaj yardımcıları.
///
/// Örnek gerçek etiket: `2701402010120`
/// - `27`    : Önek (2 hane, tartılı ürün)
/// - `01402` : Ürün PLU kodu (5 hane) -> ürün anahtarı `2701402` (7 hane)
/// - `01012` : Ağırlık gram cinsinden (5 hane) -> 1012 g = 1,012 kg
/// - `0`     : EAN-13 kontrol hanesi
class ScaleBarcode {
  const ScaleBarcode({
    required this.rawBarcode,
    required this.prefix,
    required this.plu,
    required this.productKey,
    required this.weightGrams,
  });

  final String rawBarcode;
  final String prefix;
  final String plu;

  /// `products.barcode` olarak saklanan 7 haneli sabit ürün anahtarı (ör. `2701402`).
  final String productKey;

  /// Gram cinsinden ağırlık (ör. `1012` = 1,012 kg).
  final int weightGrams;

  static const Set<String> defaultPrefixes = {'27', '28', '29'};

  /// 13 haneli EAN-13 terazi barkodunu çözer; uymuyorsa `null` döner.
  static ScaleBarcode? tryParse(
    String raw, {
    Set<String> prefixes = defaultPrefixes,
    bool verifyChecksum = true,
  }) {
    final code = raw.trim();
    if (code.length != 13 || !RegExp(r'^\d{13}$').hasMatch(code)) return null;
    final prefix = code.substring(0, 2);
    if (!prefixes.contains(prefix)) return null;
    if (verifyChecksum && !_isValidEan13Checksum(code)) return null;

    final plu = code.substring(2, 7);
    final grams = int.parse(code.substring(7, 12));
    return ScaleBarcode(
      rawBarcode: code,
      prefix: prefix,
      plu: plu,
      productKey: code.substring(0, 7),
      weightGrams: grams,
    );
  }

  static bool _isValidEan13Checksum(String code) {
    var sum = 0;
    for (var i = 0; i < 12; i++) {
      final d = code.codeUnitAt(i) - 48;
      sum += i.isEven ? d : d * 3;
    }
    final expected = (10 - (sum % 10)) % 10;
    return expected == (code.codeUnitAt(12) - 48);
  }

  /// Gram cinsinden ağırlık ve kg fiyatından (kuruş) satır tutarını hesaplar (yarım kuruş yukarı).
  /// Örn: 1012 g × 15000 kuruş/kg -> 15180 kuruş (151,80 ₺).
  static int lineTotalKurus(int grams, int pricePerKgKurus) =>
      (grams * pricePerKgKurus + 500) ~/ 1000;

  /// Hedef tutar (kuruş) ve kg fiyatından (kuruş) karşılık gelen ağırlığı gram cinsinden
  /// hesaplar (yarım gram yukarı). Kg fiyatı <= 0 veya tutar <= 0 ise 0 döner.
  /// Örn: 5000 kuruş (50 ₺) / 20000 kuruş/kg (200 ₺/kg) -> 250 g.
  static int gramsFromPriceKurus(int priceKurus, int pricePerKgKurus) {
    if (priceKurus <= 0 || pricePerKgKurus <= 0) return 0;
    return (priceKurus * 1000 + pricePerKgKurus ~/ 2) ~/ pricePerKgKurus;
  }

  /// Miktarı okunabilir biçime çevirir.
  /// Tartılı ürün: `1012` -> `"1,012 kg"`, adet ürün: `12` -> `"12"`.
  static String formatQuantity(int value, {required bool isWeighted, bool withUnit = true}) {
    if (!isWeighted) return withUnit ? '$value ad.' : '$value';
    final neg = value < 0;
    final abs = value.abs();
    final kg = abs ~/ 1000;
    final g = (abs % 1000).toString().padLeft(3, '0');
    return '${neg ? '-' : ''}$kg,$g${withUnit ? ' kg' : ''}';
  }

  /// `"1,25"`, `"0.5"`, `"2"` (kg) girdisini gram cinsinden tam sayıya çevirir (`double` yok).
  static int? parseKgToGrams(String input) {
    final s = input.trim().replaceAll(RegExp(r'\s'), '');
    if (s.isEmpty || !RegExp(r'^[\d.,]+$').hasMatch(s)) return null;
    final sepCount = ','.allMatches(s).length + '.'.allMatches(s).length;
    if (sepCount > 1) return null;
    final sepIdx = s.contains(',') ? s.indexOf(',') : s.indexOf('.');
    String whole = s;
    String frac = '';
    if (sepIdx >= 0) {
      whole = s.substring(0, sepIdx);
      frac = s.substring(sepIdx + 1);
    }
    if (whole.isEmpty) whole = '0';
    if (frac.length > 3) return null;
    return int.parse(whole) * 1000 + int.parse(frac.padRight(3, '0'));
  }
}
