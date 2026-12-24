/// Türkçe karakterleri, aksanları, birleşik işaretleri ve büyük/küçük harf farkını
/// yok sayan arama normalizasyonu.
/// "ANDIZ", "ANDİZ", "andız", "andiz", "ŞEKER", "şeker", "seker" eşleşir.
String foldForSearch(String input) {
  final b = StringBuffer();
  for (final r in input.runes) {
    // Unicode combining diacritical marks (ör. I + \u0307 = İ, S + \u0327 = Ş) atlanır.
    if (r >= 0x0300 && r <= 0x036F) continue;
    switch (String.fromCharCode(r)) {
      case 'İ':
      case 'I':
      case 'ı':
      case 'i':
      case 'Î':
      case 'î':
        b.write('i');
      case 'Ş':
      case 'ş':
        b.write('s');
      case 'Ğ':
      case 'ğ':
        b.write('g');
      case 'Ü':
      case 'ü':
      case 'Û':
      case 'û':
        b.write('u');
      case 'Ö':
      case 'ö':
        b.write('o');
      case 'Ç':
      case 'ç':
        b.write('c');
      case 'Â':
      case 'â':
        b.write('a');
      case final c:
        b.write(c.toLowerCase());
    }
  }
  return b.toString();
}
