import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Fiş/fatura fotoğrafı çekme/seçme, kalıcı uygulama klasörüne kaydetme ve
/// tam ekran yakınlaştırmalı görüntüleme yardımcıları.
class ReceiptPhotoHelper {
  ReceiptPhotoHelper._();

  static final _picker = ImagePicker();

  /// Kullanıcıya Kamera veya Galeri seçtirir; seçilen fotoğrafı uygulama belgeleri
  /// klasörüne sıkıştırılmış JPEG olarak kaydeder ve yerel dosya yolunu döndürür.
  static Future<String?> pickAndSave(BuildContext context, String receiptId) async {
    Uint8List? bytes;
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      final f = await FilePicker.pickFile(
        dialogTitle: 'Belge fotoğrafı seçin',
        type: FileType.image,
      );
      if (f == null || f.path == null) return null;
      bytes = await File(f.path!).readAsBytes();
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

    final docsDir = await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(docsDir.path, 'receipt_photos'));
    if (!await photosDir.exists()) {
      await photosDir.create(recursive: true);
    }
    final destPath = p.join(photosDir.path, '$receiptId.jpg');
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
