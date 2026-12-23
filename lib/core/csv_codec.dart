import 'dart:convert';
import 'dart:typed_data';

/// RFC-4180 uyumlu hafif CSV okuyucu/yazıcı.
/// Türkçe Excel'in `;` ayırıcısını ve UTF-8 BOM başlığını otomatik tanır.
class CsvCodec {
  CsvCodec._();

  static List<List<String>> decode(String raw) {
    var text = raw;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    if (text.trim().isEmpty) return const [];

    // İlk satırda ';' sayısı ',' sayısından fazlaysa ayırıcı ';' kabul edilir.
    final firstLineEnd = text.indexOf(RegExp(r'\r?\n'));
    final firstLine = firstLineEnd == -1 ? text : text.substring(0, firstLineEnd);
    final delimiter = ';'.allMatches(firstLine).length >= ','.allMatches(firstLine).length &&
            firstLine.contains(';')
        ? ';'
        : ',';

    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          cell.write(ch);
        }
      } else {
        if (ch == '"') {
          inQuotes = true;
        } else if (ch == delimiter) {
          row.add(cell.toString());
          cell.clear();
        } else if (ch == '\r' || ch == '\n') {
          if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') {
            i++;
          }
          row.add(cell.toString());
          cell.clear();
          if (row.any((c) => c.trim().isNotEmpty)) {
            rows.add(row);
          }
          row = <String>[];
        } else {
          cell.write(ch);
        }
      }
    }

    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      if (row.any((c) => c.trim().isNotEmpty)) {
        rows.add(row);
      }
    }
    return rows;
  }

  /// Türkçe Excel ile uyumlu UTF-8 BOM + `;` ayırıcılı CSV baytları üretir.
  static Uint8List encodeBytes(List<List<String>> rows, {String delimiter = ';'}) {
    final buf = StringBuffer('\uFEFF');
    for (final row in rows) {
      for (var i = 0; i < row.length; i++) {
        if (i > 0) buf.write(delimiter);
        final v = row[i];
        final needsQuote =
            v.contains(delimiter) || v.contains('"') || v.contains('\n') || v.contains('\r');
        if (needsQuote) {
          buf
            ..write('"')
            ..write(v.replaceAll('"', '""'))
            ..write('"');
        } else {
          buf.write(v);
        }
      }
      buf.write('\r\n');
    }
    return Uint8List.fromList(utf8.encode(buf.toString()));
  }
}
