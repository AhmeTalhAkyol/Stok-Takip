/// Tüm para değerleri kuruş cinsinden `int` olarak tutulur (double kullanılmaz).
class Money {
  Money._();

  /// "12,50", "12.5", "1.250,75", "1250" -> kuruş. Geçersizse null.
  static int? parseToKurus(String input) {
    final s = input.trim().replaceAll(RegExp(r'\s'), '');
    if (s.isEmpty || !RegExp(r'^[\d.,]+$').hasMatch(s)) return null;

    String whole = s;
    String frac = '';
    final commas = ','.allMatches(s).length;
    final dots = '.'.allMatches(s).length;

    if (commas > 0 && dots > 0) {
      // Karışık: sonuncusu ondalık ayracı, öncekiler binlik.
      final sep = s.lastIndexOf(',') > s.lastIndexOf('.') ? ',' : '.';
      final other = sep == ',' ? '.' : ',';
      final i = s.lastIndexOf(sep);
      whole = s.substring(0, i);
      frac = s.substring(i + 1);
      if (whole.contains(sep)) return null;
      if (!_validThousands(whole, other)) return null;
      whole = whole.replaceAll(other, '');
    } else if (commas + dots > 0) {
      final sep = commas > 0 ? ',' : '.';
      final count = commas + dots;
      final i = s.lastIndexOf(sep);
      final after = s.substring(i + 1);
      if (count > 1 || after.length == 3) {
        // Binlik ayracı (1.250 / 1.250.000)
        if (!_validThousands(s, sep)) return null;
        whole = s.replaceAll(sep, '');
      } else {
        whole = s.substring(0, i);
        frac = after;
      }
    }
    if (whole.isEmpty) whole = '0';
    if (!RegExp(r'^\d+$').hasMatch(whole)) return null;
    if (frac.length > 2 || (frac.isNotEmpty && !RegExp(r'^\d+$').hasMatch(frac))) {
      return null;
    }
    return int.parse(whole) * 100 + int.parse(frac.padRight(2, '0'));
  }

  static bool _validThousands(String s, String sep) =>
      RegExp('^\\d{1,3}(\\$sep\\d{3})*\$').hasMatch(s);
  /// 125050 -> "1.250,50"
  static String format(int kurus, {bool withSymbol = false}) {
    final negative = kurus < 0;
    final abs = kurus.abs();
    final lira = (abs ~/ 100).toString();
    final cents = (abs % 100).toString().padLeft(2, '0');
    final buf = StringBuffer();
    for (var i = 0; i < lira.length; i++) {
      if (i > 0 && (lira.length - i) % 3 == 0) buf.write('.');
      buf.write(lira[i]);
    }
    return '${negative ? '-' : ''}$buf,$cents${withSymbol ? ' \u20BA' : ''}';
  }

  /// Satır toplamı = adet × birim fiyat (tam sayı çarpım, hata yok).
  static int lineTotal(int quantity, int unitKurus) => quantity * unitKurus;

  /// Satır toplamından birim fiyat (yarım kuruş yukarı yuvarlanır).
  static int unitFromTotal(int totalKurus, int quantity) {
    if (quantity <= 0) return 0;
    return (totalKurus * 2 + quantity) ~/ (quantity * 2);
  }

  /// KDV hariç tutara yüzde [vatRate] KDV ekler (tam sayı, yarım kuruş yukarı yuvarlanır).
  static int addVat(int netKurus, int vatRate) {
    if (vatRate <= 0) return netKurus;
    return (netKurus * (100 + vatRate) + 50) ~/ 100;
  }

  /// KDV hariç tutardan KDV tutarını hesaplar (tam sayı, yarım kuruş yukarı yuvarlanır).
  static int vatFromNet(int netKurus, int vatRate) {
    if (vatRate <= 0) return 0;
    return (netKurus * vatRate + 50) ~/ 100;
  }

  /// KDV dahil tutarın içindeki KDV tutarını ayırır (tam sayı, yarım kuruş yukarı yuvarlanır).
  static int vatFromGross(int grossKurus, int vatRate) {
    if (vatRate <= 0) return 0;
    final net = netFromGross(grossKurus, vatRate);
    return grossKurus - net;
  }

  /// KDV dahil tutardan KDV hariç (net) tutarı hesaplar.
  static int netFromGross(int grossKurus, int vatRate) {
    if (vatRate <= 0) return grossKurus;
    return (grossKurus * 100 + (100 + vatRate) ~/ 2) ~/ (100 + vatRate);
  }

  /// Maliyet (alış) ve satış fiyatından kâr yüzdesini (1 ondalık) hesaplar.
  /// Maliyet <= 0 veya satış <= 0 ise `null` döner.
  static double? profitPercent(int costKurus, int sellingKurus) {
    if (costKurus <= 0 || sellingKurus <= 0) return null;
    return (((sellingKurus - costKurus) * 1000) / costKurus).round() / 10.0;
  }

  /// Örn: `66.7` -> `"+%66,7"`, `-10.0` -> `"-%10,0"`.
  static String formatProfitPercent(double pct) {
    final absStr = pct.abs().toStringAsFixed(1).replaceAll('.', ',');
    if (pct > 0) return '+%$absStr';
    if (pct < 0) return '-%$absStr';
    return '%$absStr';
  }
}

