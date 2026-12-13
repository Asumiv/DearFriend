import 'dart:io';

import 'package:material_ui/material_ui.dart';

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
      if (imagePath.startsWith('assets/')) {
        return _buildImageFrame(
          context,
          child: Image.asset(
            imagePath,
            width: size,
            height: size,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.high,
            errorBuilder: (context, error, stack) =>
                _buildFallback(context, bg),
          ),
        );
      }

      final file = File(imagePath);
      if (file.existsSync()) {
        return _buildImageFrame(
          context,
          child: Image.file(
            file,
            width: size,
            height: size,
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
          fontFamilyFallback: CladeFonts.serifFallback,
          fontSize: size * 0.46,
          height: 1.1,
          color: bg,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
