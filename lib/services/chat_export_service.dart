import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../data/models/chat_message.dart';

class ChatExportTooLong implements Exception {
  const ChatExportTooLong();
}

/// A local export. Nothing is uploaded, and missing images are identified
/// with a placeholder. No widget scrolling or visible desktop is needed.
class ChatExportService {
  static const int imageWidth = 760;
  static const int maxImageHeight = 12000;

  static String asText({
    required Iterable<ChatMessage> messages,
    required String personaName,
    required String userName,
    required String attachmentLabel,
  }) => [
    for (final message in messages)
      '[${message.createdAt.toLocal().toIso8601String()}] '
      '${message.role == MessageRole.user ? userName : personaName}\n'
      '${message.content}'
      '${message.hasImages ? '\n[$attachmentLabel × ${message.imagePaths.length}]' : ''}',
  ].join('\n\n');

  static Future<Uint8List> asPng({
    required List<ChatMessage> messages,
    required String personaName,
    required String userName,
    required String attachmentLabel,
    required File? Function(String) resolveImage,
  }) async {
    const inset = 28.0;
    const boxW = imageWidth - inset * 2;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final bg = ui.Paint()..color = const ui.Color(0xFFF7F1E9);
    canvas.drawRect(const ui.Rect.fromLTWH(0, 0, imageWidth * 1.0, maxImageHeight * 1.0), bg);
    final loaded = <ui.Image>[];
    final painters = <TextPainter>[];
    var y = 22.0;

    TextPainter lay(String value, double size, ui.Color color, double width) {
      final painter = TextPainter(
        text: TextSpan(text: value, style: TextStyle(color: color, fontSize: size, height: 1.36)),
        textDirection: ui.TextDirection.ltr,
      )..layout(maxWidth: width);
      painters.add(painter);
      return painter;
    }

    try {
      final heading = lay(personaName, 26, const ui.Color(0xFF312723), boxW);
      heading.paint(canvas, ui.Offset(inset, y));
      y += heading.height + 16;
      for (final m in messages) {
        if (y > maxImageHeight - 60 || loaded.length + m.imagePaths.length > 64) {
          throw const ChatExportTooLong();
        }
        final user = m.role == MessageRole.user;
        final who = user ? userName : personaName;
        final stamp = m.createdAt.toLocal().toIso8601String().substring(0, 16).replaceFirst('T', ' ');
        final title = lay('$who · $stamp', 13, const ui.Color(0xFF755D50), boxW - 28);
        final body = lay(m.content, 17, const ui.Color(0xFF312723), boxW - 28);
        var height = 28 + title.height + (m.content.isEmpty ? 0 : 5 + body.height);
        final attachments = <(ui.Image?, double, double)>[];
        for (final path in m.imagePaths) {
          ui.Image? decoded;
          final file = resolveImage(path);
          if (file != null && await file.exists() && await file.length() < 16 * 1024 * 1024) {
            try {
              final bytes = await file.readAsBytes();
              final codec = await ui.instantiateImageCodec(bytes, targetWidth: 520, allowUpscaling: false);
              try {
                decoded = (await codec.getNextFrame()).image;
              } finally {
                codec.dispose();
              }
            } catch (_) {}
          }
          if (decoded == null) {
            attachments.add((null, 0, 24));
            height += 30;
          } else {
            loaded.add(decoded);
            final scale = math.min(1.0, math.min((boxW - 28) / decoded.width, 280 / decoded.height));
            attachments.add((decoded, decoded.width * scale, decoded.height * scale));
            height += decoded.height * scale + 8;
          }
        }
        if (y + height + inset > maxImageHeight) throw const ChatExportTooLong();
        canvas.drawRRect(
          ui.RRect.fromRectAndRadius(ui.Rect.fromLTWH(inset, y, boxW, height),
              const ui.Radius.circular(12)),
          ui.Paint()..color = user ? const ui.Color(0xFFF1E1D5) : const ui.Color(0xFFFFFCF9),
        );
        var innerY = y + 14;
        title.paint(canvas, ui.Offset(inset + 14, innerY));
        innerY += title.height + 5;
        if (m.content.isNotEmpty) {
          body.paint(canvas, ui.Offset(inset + 14, innerY));
          innerY += body.height + 3;
        }
        for (final (image, w, h) in attachments) {
          if (image == null) {
            lay('[$attachmentLabel]', 14, const ui.Color(0xFF755D50), boxW - 28)
                .paint(canvas, ui.Offset(inset + 14, innerY));
          } else {
            canvas.drawImageRect(image,
                ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
                ui.Rect.fromLTWH(inset + 14, innerY, w, h), ui.Paint());
          }
          innerY += h + 6;
        }
        y += height + 9;
      }
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(imageWidth, (y + inset).ceil().clamp(1, maxImageHeight));
        try {
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          if (png == null) throw StateError('PNG encoding failed');
          return png.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }
    } finally {
      if (recorder.isRecording) recorder.endRecording().dispose();
      for (final painter in painters) {
        painter.dispose();
      }
      for (final image in loaded) {
        image.dispose();
      }
    }
  }
}
