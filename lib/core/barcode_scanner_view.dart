import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Market/depo barkodları için güvenli format ve doğrulama yardımcıları.
///
/// `itf2of5` ve `code39` zorunlu kontrol hanesi içermediği için EAN-13 barkodlarının
/// kısmi/bulanık karelerini farklı yanlış numaralar olarak okuyabilir; bu yüzden kapalıdır.
class BarcodeValidator {
  BarcodeValidator._();

  static const List<BarcodeFormat> retailFormats = [
    BarcodeFormat.ean13,
    BarcodeFormat.ean8,
    BarcodeFormat.upcA,
    BarcodeFormat.upcE,
    BarcodeFormat.code128,
    BarcodeFormat.qrCode,
  ];

  /// Tek bir karedeki okumalardan kontrol hanesi geçerli olan en güvenilir barkodu seçer.
  static String? pickValidCode(BarcodeCapture capture) {
    final candidates = <Barcode>[];
    for (final b in capture.barcodes) {
      final raw = b.rawValue?.trim();
      if (raw == null || raw.isEmpty) continue;
      if (isValidForFormat(raw, b.format)) {
        candidates.add(b);
      }
    }
    if (candidates.isEmpty) return null;
    // Aynı karede hem uzun (EAN-13 / UPC-A) hem kısa format varsa uzun olanı tercih et.
    candidates.sort((a, b) => _priority(a.format).compareTo(_priority(b.format)));
    return candidates.first.rawValue!.trim();
  }

  static int _priority(BarcodeFormat format) => switch (format) {
        BarcodeFormat.ean13 => 0,
        BarcodeFormat.upcA => 1,
        BarcodeFormat.code128 => 2,
        BarcodeFormat.qrCode => 3,
        BarcodeFormat.ean8 => 4,
        BarcodeFormat.upcE => 5,
        _ => 6,
      };

  static bool isValidForFormat(String raw, BarcodeFormat format) {
    switch (format) {
      case BarcodeFormat.ean13:
        return raw.length == 13 && _isDigits(raw) && _checkGs1(raw);
      case BarcodeFormat.upcA:
        return raw.length == 12 && _isDigits(raw) && _checkGs1(raw);
      case BarcodeFormat.ean8:
        return raw.length == 8 && _isDigits(raw) && _checkGs1(raw);
      case BarcodeFormat.upcE:
        return (raw.length == 8 || raw.length == 6) && _isDigits(raw);
      case BarcodeFormat.code128:
        return raw.length >= 4;
      case BarcodeFormat.qrCode:
        return raw.isNotEmpty;
      default:
        return false;
    }
  }

  static bool _isDigits(String s) => RegExp(r'^\d+$').hasMatch(s);

  /// Standart GS1 (EAN-13, EAN-8, UPC-A) kontrol hanesi doğrulaması.
  static bool _checkGs1(String digits) {
    var sum = 0;
    final len = digits.length;
    for (var i = 0; i < len - 1; i++) {
      final d = digits.codeUnitAt(i) - 48;
      // Sağdan sola (kontrol hanesi hariç) ilk hane ×3, sonraki ×1.
      final fromRight = (len - 2) - i;
      sum += fromRight.isEven ? d * 3 : d;
    }
    final expected = (10 - (sum % 10)) % 10;
    return expected == (digits.codeUnitAt(len - 1) - 48);
  }
}

/// Ortalanmış okuma çerçeveli (`scanWindow`) kamera bileşeni.
/// Yalnızca çerçeve içine net giren barkodları okur; kenardaki eğik/kısmi kareleri eler.
class BarcodeScannerView extends StatelessWidget {
  const BarcodeScannerView({
    super.key,
    required this.controller,
    required this.onValidBarcode,
    required this.permissionDeniedMessage,
  });

  final MobileScannerController controller;
  final ValueChanged<String> onValidBarcode;
  final String permissionDeniedMessage;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final boxW = (w * 0.84).clamp(160.0, 420.0);
        final boxH = (h * 0.48).clamp(90.0, 200.0);
        final scanRect = Rect.fromCenter(
          center: Offset(w / 2, h / 2),
          width: boxW,
          height: boxH,
        );

        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              MobileScanner(
                controller: controller,
                scanWindow: scanRect,
                onDetect: (capture) {
                  final code = BarcodeValidator.pickValidCode(capture);
                  if (code != null) onValidBarcode(code);
                },
                errorBuilder: (context, error) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      error.errorCode == MobileScannerErrorCode.permissionDenied
                          ? permissionDeniedMessage
                          : 'Kamera açılamadı: ${error.errorCode.name}',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
              IgnorePointer(
                child: CustomPaint(
                  painter: _ScanWindowPainter(
                    rect: scanRect,
                    borderColor: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ScanWindowPainter extends CustomPainter {
  const _ScanWindowPainter({required this.rect, required this.borderColor});

  final Rect rect;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    final full = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(12));
    final scrim = Path()
      ..addRect(full)
      ..addRRect(rrect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(scrim, Paint()..color = const Color(0x66000000));

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );

    // Ortada ince hedef çizgisi
    final midY = rect.center.dy;
    canvas.drawLine(
      Offset(rect.left + 12, midY),
      Offset(rect.right - 12, midY),
      Paint()
        ..color = borderColor.withValues(alpha: 0.55)
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _ScanWindowPainter oldDelegate) =>
      oldDelegate.rect != rect || oldDelegate.borderColor != borderColor;
}
