import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'scan_beep.dart';

/// Kamera tabanlı barkod taramanın desteklendiği mobil platformlar (Android / iOS).
/// Windows/Linux/macOS masaüstünde USB/Bluetooth HID barkod okuyucu veya elle giriş kullanılır.
bool get isCameraScannerSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

/// Masaüstü platformlarda [MobileScannerController] çağrılarını güvenle atlar.
extension SafeMobileScannerExt on MobileScannerController? {
  Future<void> safeStart() async {
    if (isCameraScannerSupported) await this?.start();
  }

  Future<void> safePause() async {
    if (isCameraScannerSupported) await this?.pause();
  }

  Future<void> safeStop() async {
    if (isCameraScannerSupported) await this?.stop();
  }

  Future<void> safeToggleTorch() async {
    if (isCameraScannerSupported) await this?.toggleTorch();
  }

  void safeDispose() {
    if (isCameraScannerSupported) this?.dispose();
  }
}

/// Market/depo barkodları için güvenli format ve doğrulama yardımcıları.
///
/// Türkiye'de perakende barkodları EAN-13 / EAN-8, ABD/ithal takviye ve gıda ürünleri ise
/// 12 haneli UPC-A kullanır. `upcE`, `itf2of5` ve `code39` kapalıdır; `ean13` her zaman
/// `upcA`'ya göre önceliklidir ve tüm okumalar GS1 kontrol hanesi + 2 kare doğrulamasından geçer.
class BarcodeValidator {
  BarcodeValidator._();

  static const List<BarcodeFormat> retailFormats = [
    BarcodeFormat.ean13,
    BarcodeFormat.upcA,
    BarcodeFormat.ean8,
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
    candidates.sort((a, b) => _priority(a.format).compareTo(_priority(b.format)));
    return candidates.first.rawValue!.trim();
  }

  static int _priority(BarcodeFormat format) => switch (format) {
        BarcodeFormat.ean13 => 0,
        BarcodeFormat.code128 => 1,
        BarcodeFormat.upcA => 2,
        BarcodeFormat.qrCode => 3,
        BarcodeFormat.ean8 => 4,
        _ => 5,
      };

  static bool isValidForFormat(String raw, BarcodeFormat format) {
    switch (format) {
      case BarcodeFormat.ean13:
        return raw.length == 13 && _isDigits(raw) && _checkGs1(raw);
      case BarcodeFormat.upcA:
        return raw.length == 12 && _isDigits(raw) && _checkGs1(raw);
      case BarcodeFormat.ean8:
        return raw.length == 8 && _isDigits(raw) && _checkGs1(raw);
      case BarcodeFormat.code128:
        return raw.length >= 4;
      case BarcodeFormat.qrCode:
        return raw.isNotEmpty;
      default:
        return false;
    }
  }

  static bool _isDigits(String s) => RegExp(r'^\d+$').hasMatch(s);

  /// Standart GS1 (EAN-13, EAN-8) kontrol hanesi doğrulaması.
  static bool _checkGs1(String digits) {
    var sum = 0;
    final len = digits.length;
    for (var i = 0; i < len - 1; i++) {
      final d = digits.codeUnitAt(i) - 48;
      final fromRight = (len - 2) - i;
      sum += fromRight.isEven ? d * 3 : d;
    }
    final expected = (10 - (sum % 10)) % 10;
    return expected == (digits.codeUnitAt(len - 1) - 48);
  }
}

/// Çizilmiş/yıpranmış barkodlarda tek karelik yanlış okumaları elemek için
/// aynı barkodun kısa aralıkla 2 kare üst üste gelmesini şart koşar ve
/// ardından aynı barkodun tekrar tetiklenmesini engeller.
class BarcodeStabilizer {
  BarcodeStabilizer({
    this.confirmWindow = const Duration(milliseconds: 1600),
    this.duplicateCooldown = const Duration(milliseconds: 3500),
  });

  final Duration confirmWindow;
  final Duration duplicateCooldown;

  String? _pendingCode;
  DateTime? _pendingAt;
  String? _lastAcceptedCode;
  DateTime? _lastAcceptedAt;

  /// Barkod 2 kare üst üste doğrulandıysa kodu döndürür, değilse `null`.
  /// Aynı barkod kadrajda kaldığı sürece süreyi uzatır; böylece uzun süre
  /// tutulsa bile ikinci ürün olarak tekrar eklenmez.
  String? feed(String code, {DateTime? now}) {
    final t = now ?? DateTime.now();

    if (_lastAcceptedCode == code &&
        _lastAcceptedAt != null &&
        t.difference(_lastAcceptedAt!) < duplicateCooldown) {
      // Barkod hâlâ kamera önünde duruyor -> süreyi uzat, tekrar okuma.
      _lastAcceptedAt = t;
      _pendingCode = null;
      _pendingAt = null;
      return null;
    }

    if (_pendingCode == code &&
        _pendingAt != null &&
        t.difference(_pendingAt!) <= confirmWindow) {
      _pendingCode = null;
      _pendingAt = null;
      _lastAcceptedCode = code;
      _lastAcceptedAt = t;
      return code;
    }

    _pendingCode = code;
    _pendingAt = t;
    return null;
  }

  void resetPending() {
    _pendingCode = null;
    _pendingAt = null;
  }

  void markResumed({DateTime? now}) {
    _pendingCode = null;
    _pendingAt = null;
    if (_lastAcceptedCode != null) {
      _lastAcceptedAt = now ?? DateTime.now();
    }
  }
}

/// Ortalanmış okuma çerçeveli (`scanWindow`) + 2 kare doğrulamalı kamera bileşeni.
class BarcodeScannerView extends StatefulWidget {
  const BarcodeScannerView({
    super.key,
    required this.controller,
    required this.onValidBarcode,
    required this.permissionDeniedMessage,
    this.stabilizer,
  });

  final MobileScannerController? controller;
  final ValueChanged<String> onValidBarcode;
  final String permissionDeniedMessage;
  final BarcodeStabilizer? stabilizer;

  @override
  State<BarcodeScannerView> createState() => _BarcodeScannerViewState();
}

class _BarcodeScannerViewState extends State<BarcodeScannerView> {
  late final BarcodeStabilizer _stabilizer = widget.stabilizer ?? BarcodeStabilizer();

  @override
  Widget build(BuildContext context) {
    if (!isCameraScannerSupported || widget.controller == null) {
      final theme = Theme.of(context);
      return Container(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.qr_code_scanner, size: 44, color: theme.colorScheme.primary),
            const SizedBox(height: 10),
            Text(
              'USB / Bluetooth Barkod Okuyucu Hazır',
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              'Masaüstü sürümünde barkod okuyucunuzla okutabilir veya aşağıdaki alandan barkod / ürün adı girebilirsiniz.',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final boxW = (w * 0.84).clamp(160.0, 420.0);
        final boxH = (h * 0.48).clamp(90.0, 200.0);
        final visualRect = Rect.fromCenter(
          center: Offset(w / 2, h / 2),
          width: boxW,
          height: boxH,
        );
        // Gerçek tarama penceresini görsel çerçeveden biraz daha geniş tut ki
        // barkodun sol/sağ sessiz bölgeleri (quiet zone) kesilmesin.
        final detectRect = Rect.fromCenter(
          center: Offset(w / 2, h / 2),
          width: (w * 0.94).clamp(boxW, w),
          height: (h * 0.72).clamp(boxH, h),
        );

        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              MobileScanner(
                controller: widget.controller!,
                scanWindow: detectRect,
                onDetect: (capture) {
                  final code = BarcodeValidator.pickValidCode(capture);
                  if (code == null) return;
                  final confirmed = _stabilizer.feed(code);
                  if (confirmed != null) widget.onValidBarcode(confirmed);
                },
                errorBuilder: (context, error) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      error.errorCode == MobileScannerErrorCode.permissionDenied
                          ? widget.permissionDeniedMessage
                          : 'Kamera açılamadı: ${error.errorCode.name}',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
              IgnorePointer(
                child: CustomPaint(
                  painter: _ScanWindowPainter(
                    rect: visualRect,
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

/// Tek bir barkod okutup sonucu döndüren tarayıcı (mobilde kamera, masaüstünde giriş penceresi).
Future<String?> scanSingleBarcode(BuildContext context, {String title = 'Barkod Okut'}) async {
  if (!isCameraScannerSupported) {
    final ctrl = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) {
            final t = v.trim();
            if (t.isNotEmpty) Navigator.pop(ctx, t);
          },
          decoration: const InputDecoration(
            labelText: 'Barkod okutun veya yazın',
            prefixIcon: Icon(Icons.qr_code),
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç')),
          FilledButton(
            onPressed: () {
              final t = ctrl.text.trim();
              if (t.isNotEmpty) Navigator.pop(ctx, t);
            },
            child: const Text('Tamam'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return res;
  }
  return Navigator.of(context).push<String>(
    MaterialPageRoute(builder: (_) => _SingleBarcodeScanScreen(title: title)),
  );
}

class _SingleBarcodeScanScreen extends StatefulWidget {
  const _SingleBarcodeScanScreen({required this.title});
  final String title;

  @override
  State<_SingleBarcodeScanScreen> createState() => _SingleBarcodeScanScreenState();
}

class _SingleBarcodeScanScreenState extends State<_SingleBarcodeScanScreen> {
  final _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    detectionTimeoutMs: 100,
    autoZoom: true,
    formats: BarcodeValidator.retailFormats,
  );
  bool _popped = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onScanned(String code) {
    if (_popped || !mounted) return;
    _popped = true;
    ScanBeep.play();
    Navigator.of(context).pop(code);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: 'Fener',
            icon: const Icon(Icons.flashlight_on_outlined),
            onPressed: () => _controller.toggleTorch(),
          ),
        ],
      ),
      body: BarcodeScannerView(
        controller: _controller,
        onValidBarcode: _onScanned,
        permissionDeniedMessage:
            'Kamera izni verilmedi. Lütfen uygulama ayarlarından kamera iznini açın.',
      ),
    );
  }
}
