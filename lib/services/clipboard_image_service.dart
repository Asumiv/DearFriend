import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'chat_image_store.dart';

/// Reads image attachments directly from the OS clipboard via the app's native
/// desktop `MethodChannel` without adding heavy third-party clipboard plugins.
class ClipboardImageService {
  const ClipboardImageService._();

  static const MethodChannel _channel = MethodChannel('dear_friend/window');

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
      final rawList =
          await _channel.invokeMethod<List<dynamic>>('readClipboardImages');
      if (rawList == null || rawList.isEmpty) {
        return const [];
      }

      final images = <PendingChatImage>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final rawBytes = item['bytes'];
        if (rawBytes is! Uint8List || rawBytes.isEmpty) continue;
        final fileName = item['fileName']?.toString();
        final mime =
            ChatImageStore.detectMimeType(rawBytes, fileName: fileName);
        if (mime == null) continue;
        images.add(PendingChatImage(bytes: rawBytes, fileName: fileName));
      }
      return images;
    } catch (_) {
      return const [];
    }
  }
}
