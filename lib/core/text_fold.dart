/// Türkçe karakterleri ve büyük/küçük harf farkını yok sayan arama normalizasyonu.
/// "ŞEKER", "şeker", "seker" hepsi "seker" olur.
String foldForSearch(String input) {
  final b = StringBuffer();
  for (final r in input.runes) {
    switch (String.fromCharCode(r)) {
      case 'İ':
      case 'I':
      case 'ı':
      case 'i':
        b.write('i');
      case 'Ş':
      case 'ş':
        b.write('s');
      case 'Ğ':
      case 'ğ':
        b.write('g');
      case 'Ü':
      case 'ü':
        b.write('u');
      case 'Ö':
      case 'ö':
        b.write('o');
      case 'Ç':
      case 'ç':
        b.write('c');
      case final c:
        b.write(c.toLowerCase());
    }
  }
  return b.toString();
}
