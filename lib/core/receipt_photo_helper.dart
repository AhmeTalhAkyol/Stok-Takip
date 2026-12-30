import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Görsel baytlarının başlığından (magic bytes) dosya uzantısı ve MIME türünü tespit eder.
({String extension, String mimeType}) detectImageFormat(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return (extension: 'png', mimeType: 'image/png');
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return (extension: 'webp', mimeType: 'image/webp');
  }
  return (extension: 'jpg', mimeType: 'image/jpeg');
}

/// Fiş/fatura fotoğrafı çekme/seçme, kalıcı uygulama klasörüne kaydetme ve
/// tam ekran yakınlaştırmalı görüntüleme yardımcıları.
class ReceiptPhotoHelper {
  ReceiptPhotoHelper._();

  static final _picker = ImagePicker();
  static const int _desktopMaxWidth = 1600;
  static const int _desktopResizeThresholdBytes = 2 * 1024 * 1024;

  static bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  /// Masaüstünde büyük görselleri (2 MB üzeri) en fazla 1600 px genişliğe küçültür.
  static Future<Uint8List> _normalizeDesktopImageBytes(Uint8List rawBytes) async {
    if (rawBytes.length <= _desktopResizeThresholdBytes) return rawBytes;
    ui.Codec? codec;
    ui.Image? image;
    try {
      codec = await ui.instantiateImageCodec(
        rawBytes,
        targetWidth: _desktopMaxWidth,
      );
      final frame = await codec.getNextFrame();
      image = frame.image;
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData != null) {
        final resized = byteData.buffer.asUint8List();
        if (resized.length < rawBytes.length) return resized;
      }
    } catch (_) {
      // Yeniden boyutlandırma başarısızsa özgün baytları koru.
    } finally {
      image?.dispose();
      codec?.dispose();
    }
    return rawBytes;
  }

  /// Kullanıcıya Kamera veya Galeri seçtirir; seçilen fotoğrafı uygulama klasörüne
  /// kaydeder ve yerel dosya yolunu döndürür.
  static Future<String?> pickAndSave(BuildContext context, String receiptId) async {
    Uint8List? bytes;
    if (_isDesktop) {
      final f = await FilePicker.pickFile(
        dialogTitle: 'Belge fotoğrafı seçin',
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
      );
      if (f == null || f.path == null) return null;
      bytes = await _normalizeDesktopImageBytes(await File(f.path!).readAsBytes());
    } else {
      final source = await showModalBottomSheet<ImageSource>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.camera_alt_outlined),
                title: const Text('Kamera ile çek'),
                onTap: () => Navigator.pop(ctx, ImageSource.camera),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Galeriden seç'),
                onTap: () => Navigator.pop(ctx, ImageSource.gallery),
              ),
            ],
          ),
        ),
      );
      if (source == null) return null;

      final picked = await _picker.pickImage(
        source: source,
        maxWidth: 1600,
        imageQuality: 75,
      );
      if (picked == null) return null;
      bytes = await picked.readAsBytes();
    }

    // Masaüstünde veritabanı ile aynı uygulama destek klasörünü kullan (Belgelerim klasörünü kirletme).
    final baseDir = _isDesktop
        ? await getApplicationSupportDirectory()
        : await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(baseDir.path, 'receipt_photos'));
    if (!await photosDir.exists()) {
      await photosDir.create(recursive: true);
    }
    final format = detectImageFormat(bytes);
    final destPath = p.join(photosDir.path, '$receiptId.${format.extension}');
    final file = File(destPath);
    await file.writeAsBytes(bytes, flush: true);
    await FileImage(file).evict();
    return destPath;
  }

  /// Yerel dosya veya bulut URL'sinden fotoğrafı tam ekran yakınlaştırmalı açar.
  static void showViewer(
    BuildContext context, {
    String? localPath,
    String? remoteUrl,
    String title = 'Belge Fotoğrafı',
  }) {
    final hasLocal = localPath != null && localPath.isNotEmpty && File(localPath).existsSync();
    final hasRemote = remoteUrl != null && remoteUrl.isNotEmpty;
    if (!hasLocal && !hasRemote) return;

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(title),
          ),
          body: Center(
            child: InteractiveViewer(
              minScale: 0.8,
              maxScale: 5,
              child: hasLocal
                  ? Image.file(File(localPath), fit: BoxFit.contain)
                  : Image.network(
                      remoteUrl!,
                      fit: BoxFit.contain,
                      loadingBuilder: (_, child, progress) => progress == null
                          ? child
                          : const CircularProgressIndicator(color: Colors.white),
                      errorBuilder: (_, _, _) => const Text(
                        'Fotoğraf yüklenemedi (internet bağlantınızı kontrol edin).',
                        style: TextStyle(color: Colors.white),
                        textAlign: TextAlign.center,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
