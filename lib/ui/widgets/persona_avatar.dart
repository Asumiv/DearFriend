import 'dart:io';

import 'package:material_ui/material_ui.dart';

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
      final file = File(imagePath);
      if (file.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(size * 0.34),
          child: Image.file(
            file,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (context, error, stack) => _buildFallback(bg),
          ),
        );
      }
    }

    return _buildFallback(bg);
  }

  Widget _buildFallback(Color bg) {
    final symbol = persona.avatarEmoji.trim().isNotEmpty
        ? persona.avatarEmoji.trim()
        : (persona.name.isNotEmpty ? persona.name.characters.first : '友');

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(size * 0.34),
        border: Border.all(color: bg.withValues(alpha: 0.32), width: 1),
      ),
      alignment: Alignment.center,
      child: Text(
        symbol,
        style: TextStyle(
          fontSize: size * 0.48,
          height: 1.1,
          color: bg,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
