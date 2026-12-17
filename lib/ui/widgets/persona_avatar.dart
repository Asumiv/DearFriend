import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/persona.dart';

class PersonaAvatar extends StatelessWidget {
  const PersonaAvatar({
    super.key,
    required this.persona,
    this.size = 36,
  });

  final Persona persona;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bg = Color(persona.avatarColor);
    final imagePath = persona.avatarImagePath;

    if (imagePath != null && imagePath.isNotEmpty) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final cachePx = (size * dpr).round().clamp(24, 512);
      if (imagePath.startsWith('assets/')) {
        return _buildImageFrame(
          context,
          child: Image.asset(
            imagePath,
            width: size,
            height: size,
            cacheWidth: cachePx,
            cacheHeight: cachePx,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.high,
            errorBuilder: (context, error, stack) =>
                _buildFallback(context, bg),
          ),
        );
      }

      final file = _resolveAvatarFile(context, imagePath);
      if (file != null) {
        return _buildImageFrame(
          context,
          child: Image.file(
            file,
            width: size,
            height: size,
            cacheWidth: cachePx,
            cacheHeight: cachePx,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.high,
            errorBuilder: (context, error, stack) =>
                _buildFallback(context, bg),
          ),
        );
      }
    }

    return _buildFallback(context, bg);
  }

  File? _resolveAvatarFile(BuildContext context, String imagePath) {
    if (p.isAbsolute(imagePath)) {
      return File(imagePath);
    }
    try {
      return Provider.of<AppState>(context, listen: false)
          .resolveChatImageFile(imagePath);
    } catch (_) {
      return File(imagePath);
    }
  }

  Widget _buildImageFrame(
    BuildContext context, {
    required Widget child,
  }) {
    return Container(
      width: size,
      height: size,
      foregroundDecoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: context.warm.hairline),
      ),
      child: ClipOval(
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }

  Widget _buildFallback(BuildContext context, Color bg) {
    final symbol = persona.avatarEmoji.trim().isNotEmpty
        ? persona.avatarEmoji.trim()
        : (persona.name.isNotEmpty ? persona.name.characters.first : '友');

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.14),
        shape: BoxShape.circle,
        border: Border.all(color: bg.withValues(alpha: 0.30)),
      ),
      alignment: Alignment.center,
      child: Text(
        symbol,
        style: TextStyle(
          fontFamily: CladeFonts.serifFamily,
          fontFamilyFallback: [
            ...CladeFonts.serifFallback,
            if (CladeFonts.isWindowsDesktop) 'Segoe UI Emoji',
          ],
          fontSize: size * 0.46,
          height: 1.1,
          color: bg,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
