import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'chat_image_store.dart';

/// Reads image attachments directly from the OS clipboard via the app's native
/// desktop `MethodChannel` without adding heavy third-party clipboard plugins.
class ClipboardImageService {
  const ClipboardImageService._();

  static const MethodChannel _channel = MethodChannel('dear_friend/window');

  static bool get canWriteImage =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS);

  /// Normalize supported encodings into a clipboard image rather than copying
  /// a pathname or opening a temporary file. Large originals are sampled for
  /// the clipboard only; export always uses the unchanged file.
  static Future<bool> writeClipboardImage(Uint8List bytes) async {
    if (!canWriteImage ||
        bytes.isEmpty ||
        bytes.length > ChatImageStore.maxRawFileBytes) {
      return false;
    }
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      const maxSide = 4096;
      final width = descriptor.width;
      final height = descriptor.height;
      codec = await descriptor.instantiateCodec(
        targetWidth: width >= height && width > maxSide ? maxSide : null,
        targetHeight: height > width && height > maxSide ? maxSide : null,
      );
      image = (await codec.getNextFrame()).image;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null || data.lengthInBytes == 0) return false;
      return await _channel.invokeMethod<bool>(
            'writeClipboardImage',
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          ) ==
          true;
    } catch (_) {
      return false;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  /// Optional override for deterministic widget/unit tests.
  @visibleForTesting
  static Future<List<PendingChatImage>> Function()? debugReaderOverride;

  /// Returns pasted images currently on the OS clipboard, or an empty list if
  /// the clipboard holds plain text or is unsupported on the current platform.
  static Future<List<PendingChatImage>> readClipboardImages() async {
    final override = debugReaderOverride;
    if (override != null) {
      return override();
    }

    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.windows &&
            defaultTargetPlatform != TargetPlatform.macOS)) {
      return const [];
    }

    try {
      final rawList = await _channel.invokeMethod<List<dynamic>>(
        'readClipboardImages',
      );
      if (rawList == null || rawList.isEmpty) {
        return const [];
      }

      final images = <PendingChatImage>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final rawBytes = item['bytes'];
        if (rawBytes is! Uint8List || rawBytes.isEmpty) continue;
        final fileName = item['fileName']?.toString();
        final mime = ChatImageStore.detectMimeType(
          rawBytes,
          fileName: fileName,
        );
        if (mime == null) continue;
        images.add(PendingChatImage(bytes: rawBytes, fileName: fileName));
      }
      return images;
    } catch (_) {
      return const [];
    }
  }
}
