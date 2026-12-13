import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Design tokens for the warm minimalist theme (inspired by warm paper & calm charcoal).
class WarmPalette extends ThemeExtension<WarmPalette> {
  const WarmPalette({
    required this.canvas,
    required this.sidebar,
    required this.surface,
    required this.surfaceElevated,
    required this.userBubble,
    required this.assistantBubble,
    required this.accent,
    required this.accentSoft,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.border,
    required this.danger,
    required this.success,
  });

  final Color canvas;
  final Color sidebar;
  final Color surface;
  final Color surfaceElevated;
  final Color userBubble;
  final Color assistantBubble;
  final Color accent;
  final Color accentSoft;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color border;
  final Color danger;
  final Color success;

  static const WarmPalette light = WarmPalette(
    canvas: Color(0xFFFAF8F5),
    sidebar: Color(0xFFF3EFEA),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFF7F4EF),
    userBubble: Color(0xFFECE6DD),
    assistantBubble: Color(0x00000000),
    accent: Color(0xFFC46D4E),
    accentSoft: Color(0x1AC46D4E),
    textPrimary: Color(0xFF262421),
    textSecondary: Color(0xFF6B655E),
    textMuted: Color(0xFF9C958C),
    border: Color(0xFFE7E1D8),
    danger: Color(0xFFC44D47),
    success: Color(0xFF4A8B64),
  );

  static const WarmPalette dark = WarmPalette(
    canvas: Color(0xFF191817),
    sidebar: Color(0xFF211F1D),
    surface: Color(0xFF262422),
    surfaceElevated: Color(0xFF2E2B28),
    userBubble: Color(0xFF302D2A),
    assistantBubble: Color(0x00000000),
    accent: Color(0xFFD9876A),
    accentSoft: Color(0x22D9876A),
    textPrimary: Color(0xFFEFEDE8),
    textSecondary: Color(0xFFA8A29A),
    textMuted: Color(0xFF767069),
    border: Color(0xFF34312D),
    danger: Color(0xFFE06C65),
    success: Color(0xFF6BB085),
  );

  @override
  WarmPalette copyWith({
    Color? canvas,
    Color? sidebar,
    Color? surface,
    Color? surfaceElevated,
    Color? userBubble,
    Color? assistantBubble,
    Color? accent,
    Color? accentSoft,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? border,
    Color? danger,
    Color? success,
  }) {
    return WarmPalette(
      canvas: canvas ?? this.canvas,
      sidebar: sidebar ?? this.sidebar,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      userBubble: userBubble ?? this.userBubble,
      assistantBubble: assistantBubble ?? this.assistantBubble,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      border: border ?? this.border,
      danger: danger ?? this.danger,
      success: success ?? this.success,
    );
  }

  @override
  WarmPalette lerp(ThemeExtension<WarmPalette>? other, double t) {
    if (other is! WarmPalette) return this;
    return WarmPalette(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      userBubble: Color.lerp(userBubble, other.userBubble, t)!,
      assistantBubble: Color.lerp(assistantBubble, other.assistantBubble, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      border: Color.lerp(border, other.border, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      success: Color.lerp(success, other.success, t)!,
    );
  }
}

extension WarmThemeContext on BuildContext {
  WarmPalette get warm =>
      Theme.of(this).extension<WarmPalette>() ?? WarmPalette.light;
}

class AppTheme {
  static bool get isWindowsDesktop => !kIsWeb && Platform.isWindows;

  static String? get platformFontFamily =>
      isWindowsDesktop ? 'Microsoft YaHei UI' : null;

  static List<String>? get platformFontFallback => isWindowsDesktop
      ? const ['Microsoft YaHei', 'Segoe UI', 'Segoe UI Emoji']
      : null;

  static ThemeData build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final palette = isDark ? WarmPalette.dark : WarmPalette.light;
    final fontFamily = platformFontFamily;
    final fontFallback = platformFontFallback;

    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: palette.accent,
      onPrimary: Colors.white,
      secondary: palette.accent,
      onSecondary: Colors.white,
      error: palette.danger,
      onError: Colors.white,
      surface: palette.surface,
      onSurface: palette.textPrimary,
      outline: palette.border,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFallback,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: palette.canvas,
      dividerColor: palette.border,
      dividerTheme: DividerThemeData(
        color: palette.border,
        thickness: 1,
        space: 1,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: palette.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: palette.border),
        ),
        textStyle: TextStyle(
          color: palette.textPrimary,
          fontSize: 14,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFallback,
        ),
      ),
      splashFactory: InkSparkle.splashFactory,
      extensions: [palette],
      appBarTheme: AppBarTheme(
        backgroundColor: palette.canvas,
        foregroundColor: palette.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: palette.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFallback,
        ),
      ),
      cardTheme: CardThemeData(
        color: palette.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: palette.border),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: palette.border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.surfaceElevated,
        hintStyle: TextStyle(color: palette.textMuted, fontSize: 14),
        labelStyle: TextStyle(color: palette.textSecondary, fontSize: 13),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: palette.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: palette.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: palette.accent, width: 1.4),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: palette.accent,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            fontFamily: fontFamily,
            fontFamilyFallback: fontFallback,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: palette.textPrimary,
          side: BorderSide(color: palette.border),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: palette.accent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isDark
            ? const Color(0xFF33302D)
            : const Color(0xFF2B2825),
        contentTextStyle: TextStyle(
          color: const Color(0xFFFAF8F5),
          fontFamily: fontFamily,
          fontFamilyFallback: fontFallback,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      textTheme: TextTheme(
        bodyLarge: TextStyle(
          color: palette.textPrimary,
          fontSize: 15.5,
          height: 1.6,
        ),
        bodyMedium: TextStyle(
          color: palette.textPrimary,
          fontSize: 14.5,
          height: 1.55,
        ),
        bodySmall: TextStyle(
          color: palette.textSecondary,
          fontSize: 12.5,
          height: 1.45,
        ),
        titleMedium: TextStyle(
          color: palette.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        titleSmall: TextStyle(
          color: palette.textSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Curated muted warm avatar colors for personas.
const List<int> kWarmAvatarColors = [
  0xFFC46D4E, // Terracotta
  0xFF7B8E78, // Sage
  0xFF6B8196, // Slate Blue
  0xFFB38B59, // Warm Ochre
  0xFF9A7485, // Dusty Mauve
  0xFF7D786F, // Warm Stone
  0xFF5D8A82, // Muted Teal
  0xFFA86A5B, // Clay Rose
];
