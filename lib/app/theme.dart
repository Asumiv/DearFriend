import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Concentric border-radius tokens matching Clade's editorial warm-paper system.
abstract final class CladeRadius {
  static const double modal = 20;
  static const double card = 16;
  static const double box = 14;
  static const double tile = 12;
  static const double row = 11;
  static const double tooltip = 10;
  static const double pill = 9;
  static const double control = 8;
  static const double tag = 6;
  static const double full = 9999;
}

/// Motion curves and durations mirrored from Clade (`--ease-editorial`, `EASE_OUT`).
abstract final class CladeMotion {
  static const Curve editorial = Cubic(0.22, 1.0, 0.36, 1.0);
  static const Curve easeOut = Cubic(0.16, 1.0, 0.3, 1.0);

  static const Duration fast = Duration(milliseconds: 140);
  static const Duration base = Duration(milliseconds: 200);
  static const Duration themeSwitch = Duration(milliseconds: 240);
  static const Duration page = Duration(milliseconds: 260);
}

/// Editorial font stacks (serif display, crisp UI sans, monospace technical metadata).
abstract final class CladeFonts {
  static bool get isWindowsDesktop => !kIsWeb && Platform.isWindows;
  static bool get isMacOSDesktop => !kIsWeb && Platform.isMacOS;
  static bool get isIOS => !kIsWeb && Platform.isIOS;
  static bool get isApplePlatform => isMacOSDesktop || isIOS;

  static String? get sansFamily =>
      isWindowsDesktop ? 'Segoe UI Variable Text' : null;

  static List<String> get sansFallback => isWindowsDesktop
      ? const [
          'Segoe UI',
          'Microsoft YaHei UI',
          'Microsoft YaHei',
          'Segoe UI Emoji',
        ]
      : isApplePlatform
          ? const ['PingFang SC', 'Hiragino Sans GB', 'Helvetica Neue', 'sans-serif']
          : const ['PingFang SC', 'Noto Sans SC', 'sans-serif'];

  static String get serifFamily =>
      (isWindowsDesktop || isApplePlatform) ? 'Georgia' : 'serif';

  static List<String> get serifFallback => isWindowsDesktop
      ? const [
          'Noto Serif SC',
          'Source Han Serif SC',
          'STSong',
          'SimSun',
          'Microsoft YaHei UI',
        ]
      : const ['Songti SC', 'STSong', 'Noto Serif SC', 'serif'];

  static String get monoFamily => isWindowsDesktop
      ? 'Cascadia Mono'
      : isMacOSDesktop
          ? 'SF Mono'
          : isIOS
              ? 'Menlo'
              : 'monospace';

  static List<String> get monoFallback => isWindowsDesktop
      ? const ['JetBrains Mono', 'Consolas', 'Microsoft YaHei UI', 'monospace']
      : isApplePlatform
          ? const ['Menlo', 'JetBrains Mono', 'Monaco', 'monospace']
          : const ['JetBrains Mono', 'Roboto Mono', 'monospace'];

  static TextStyle serif(
    BuildContext context, {
    double size = 24,
    FontWeight weight = FontWeight.w400,
    double? height,
    double? letterSpacing,
    Color? color,
  }) {
    return TextStyle(
      fontFamily: serifFamily,
      fontFamilyFallback: serifFallback,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: letterSpacing,
      color: color ?? context.warm.ink,
    );
  }

  static TextStyle mono(
    BuildContext context, {
    double size = 12,
    FontWeight weight = FontWeight.w400,
    double? height,
    double? letterSpacing,
    Color? color,
    bool tabular = true,
  }) {
    return TextStyle(
      fontFamily: monoFamily,
      fontFamilyFallback: monoFallback,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: letterSpacing,
      color: color ?? context.warm.textMuted,
      fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
    );
  }
}

/// Exact Clade warm-paper light & warm-charcoal dark color tokens.
///
/// Retains legacy getter aliases (`sidebar`, `surface`, `accent`, `accentSoft`,
/// `textPrimary`, `textSecondary`, `textMuted`, `border`) so all components
/// migrate seamlessly onto the Clade palette.
class WarmPalette extends ThemeExtension<WarmPalette> {
  const WarmPalette({
    required this.canvas,
    required this.surfaceSoft,
    required this.surfaceCard,
    required this.surfaceStrong,
    required this.surfaceElevated,
    required this.inputBg,
    required this.hairline,
    required this.hairlineSoft,
    required this.ink,
    required this.bodyStrong,
    required this.body,
    required this.muted,
    required this.mutedSoft,
    required this.primary,
    required this.primaryActive,
    required this.primaryDisabled,
    required this.primaryWash,
    required this.primaryRing,
    required this.onPrimary,
    required this.teal,
    required this.amber,
    required this.success,
    required this.warning,
    required this.warningWash,
    required this.danger,
    required this.dangerWash,
    required this.backdropAccent,
    required this.hoverShadow,
    required this.modalShadow,
    required this.userBubble,
  });

  final Color canvas;
  final Color surfaceSoft;
  final Color surfaceCard;
  final Color surfaceStrong;
  final Color surfaceElevated;
  final Color inputBg;
  final Color hairline;
  final Color hairlineSoft;
  final Color ink;
  final Color bodyStrong;
  final Color body;
  final Color muted;
  final Color mutedSoft;
  final Color primary;
  final Color primaryActive;
  final Color primaryDisabled;
  final Color primaryWash;
  final Color primaryRing;
  final Color onPrimary;
  final Color teal;
  final Color amber;
  final Color success;
  final Color warning;
  final Color warningWash;
  final Color danger;
  final Color dangerWash;
  final Color backdropAccent;
  final Color hoverShadow;
  final Color modalShadow;
  final Color userBubble;

  // Semantic aliases for readability & backward compatibility
  Color get sidebar => canvas;
  Color get surface => canvas;
  Color get assistantBubble => Colors.transparent;
  Color get accent => primary;
  Color get accentSoft => primaryWash;
  Color get textPrimary => ink;
  Color get textSecondary => muted;
  Color get textMuted => mutedSoft;
  Color get border => hairline;

  /// Exact Clade Light Mode tokens (`:root`).
  static const WarmPalette light = WarmPalette(
    canvas: Color(0xFFFAF9F5),
    surfaceSoft: Color(0xFFF5F0E8),
    surfaceCard: Color(0xFFEFE9DE),
    surfaceStrong: Color(0xFFE8E0D2),
    surfaceElevated: Color(0xFFFAF9F5),
    inputBg: Color(0xFFFAF9F5),
    hairline: Color(0xFFE6DFD8),
    hairlineSoft: Color(0xFFEBE6DF),
    ink: Color(0xFF141413),
    bodyStrong: Color(0xFF252523),
    body: Color(0xFF3D3D3A),
    muted: Color(0xFF6C6A64),
    mutedSoft: Color(0xFF8E8B82),
    primary: Color(0xFFCC785C),
    primaryActive: Color(0xFFA9583E),
    primaryDisabled: Color(0xFFE6DFD8),
    primaryWash: Color(0x1CCC785C),
    primaryRing: Color(0x29CC785C),
    onPrimary: Color(0xFFFFFFFF),
    teal: Color(0xFF5DB8A6),
    amber: Color(0xFFE8A55A),
    success: Color(0xFF5DB872),
    warning: Color(0xFFD4A017),
    warningWash: Color(0x1CD4A017),
    danger: Color(0xFFC64545),
    dangerWash: Color(0x1AC64545),
    backdropAccent: Color(0xFFD97757),
    hoverShadow: Color(0x14141413),
    modalShadow: Color(0x29141413),
    userBubble: Color(0xFFEFE9DE),
  );

  /// Exact Clade Dark Mode tokens (`[data-theme="dark"]`).
  static const WarmPalette dark = WarmPalette(
    canvas: Color(0xFF181715),
    surfaceSoft: Color(0xFF1F1E1B),
    surfaceCard: Color(0xFF1F1E1B),
    surfaceStrong: Color(0xFF252320),
    surfaceElevated: Color(0xFF252320),
    inputBg: Color(0xFF181715),
    hairline: Color(0xFF2D2B27),
    hairlineSoft: Color(0xFF262421),
    ink: Color(0xFFFAF9F5),
    bodyStrong: Color(0xFFECEAE4),
    body: Color(0xFFD3D0C8),
    muted: Color(0xFFA09D96),
    mutedSoft: Color(0xFF78756E),
    primary: Color(0xFFCC785C),
    primaryActive: Color(0xFFA9583E),
    primaryDisabled: Color(0xFF2D2B27),
    primaryWash: Color(0x29CC785C),
    primaryRing: Color(0x3DCC785C),
    onPrimary: Color(0xFFFFFFFF),
    teal: Color(0xFF5DB8A6),
    amber: Color(0xFFE8A55A),
    success: Color(0xFF5DB872),
    warning: Color(0xFFE8A55A),
    warningWash: Color(0x24E8A55A),
    danger: Color(0xFFDC6868),
    dangerWash: Color(0x24DC6868),
    backdropAccent: Color(0xFFD97757),
    hoverShadow: Color(0x59000000),
    modalShadow: Color(0x9E000000),
    userBubble: Color(0xFF252320),
  );

  @override
  WarmPalette copyWith({
    Color? canvas,
    Color? surfaceSoft,
    Color? surfaceCard,
    Color? surfaceStrong,
    Color? surfaceElevated,
    Color? inputBg,
    Color? hairline,
    Color? hairlineSoft,
    Color? ink,
    Color? bodyStrong,
    Color? body,
    Color? muted,
    Color? mutedSoft,
    Color? primary,
    Color? primaryActive,
    Color? primaryDisabled,
    Color? primaryWash,
    Color? primaryRing,
    Color? onPrimary,
    Color? teal,
    Color? amber,
    Color? success,
    Color? warning,
    Color? warningWash,
    Color? danger,
    Color? dangerWash,
    Color? backdropAccent,
    Color? hoverShadow,
    Color? modalShadow,
    Color? userBubble,
  }) {
    return WarmPalette(
      canvas: canvas ?? this.canvas,
      surfaceSoft: surfaceSoft ?? this.surfaceSoft,
      surfaceCard: surfaceCard ?? this.surfaceCard,
      surfaceStrong: surfaceStrong ?? this.surfaceStrong,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      inputBg: inputBg ?? this.inputBg,
      hairline: hairline ?? this.hairline,
      hairlineSoft: hairlineSoft ?? this.hairlineSoft,
      ink: ink ?? this.ink,
      bodyStrong: bodyStrong ?? this.bodyStrong,
      body: body ?? this.body,
      muted: muted ?? this.muted,
      mutedSoft: mutedSoft ?? this.mutedSoft,
      primary: primary ?? this.primary,
      primaryActive: primaryActive ?? this.primaryActive,
      primaryDisabled: primaryDisabled ?? this.primaryDisabled,
      primaryWash: primaryWash ?? this.primaryWash,
      primaryRing: primaryRing ?? this.primaryRing,
      onPrimary: onPrimary ?? this.onPrimary,
      teal: teal ?? this.teal,
      amber: amber ?? this.amber,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      warningWash: warningWash ?? this.warningWash,
      danger: danger ?? this.danger,
      dangerWash: dangerWash ?? this.dangerWash,
      backdropAccent: backdropAccent ?? this.backdropAccent,
      hoverShadow: hoverShadow ?? this.hoverShadow,
      modalShadow: modalShadow ?? this.modalShadow,
      userBubble: userBubble ?? this.userBubble,
    );
  }

  @override
  WarmPalette lerp(ThemeExtension<WarmPalette>? other, double t) {
    if (other is! WarmPalette) return this;
    return WarmPalette(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surfaceSoft: Color.lerp(surfaceSoft, other.surfaceSoft, t)!,
      surfaceCard: Color.lerp(surfaceCard, other.surfaceCard, t)!,
      surfaceStrong: Color.lerp(surfaceStrong, other.surfaceStrong, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      inputBg: Color.lerp(inputBg, other.inputBg, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      hairlineSoft: Color.lerp(hairlineSoft, other.hairlineSoft, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      bodyStrong: Color.lerp(bodyStrong, other.bodyStrong, t)!,
      body: Color.lerp(body, other.body, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      mutedSoft: Color.lerp(mutedSoft, other.mutedSoft, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      primaryActive: Color.lerp(primaryActive, other.primaryActive, t)!,
      primaryDisabled: Color.lerp(primaryDisabled, other.primaryDisabled, t)!,
      primaryWash: Color.lerp(primaryWash, other.primaryWash, t)!,
      primaryRing: Color.lerp(primaryRing, other.primaryRing, t)!,
      onPrimary: Color.lerp(onPrimary, other.onPrimary, t)!,
      teal: Color.lerp(teal, other.teal, t)!,
      amber: Color.lerp(amber, other.amber, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningWash: Color.lerp(warningWash, other.warningWash, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerWash: Color.lerp(dangerWash, other.dangerWash, t)!,
      backdropAccent: Color.lerp(backdropAccent, other.backdropAccent, t)!,
      hoverShadow: Color.lerp(hoverShadow, other.hoverShadow, t)!,
      modalShadow: Color.lerp(modalShadow, other.modalShadow, t)!,
      userBubble: Color.lerp(userBubble, other.userBubble, t)!,
    );
  }
}

extension WarmThemeContext on BuildContext {
  WarmPalette get warm =>
      Theme.of(this).extension<WarmPalette>() ?? WarmPalette.light;

  bool get isDarkMode => Theme.of(this).brightness == Brightness.dark;
}

class AppTheme {
  static bool get isWindowsDesktop => CladeFonts.isWindowsDesktop;

  static String? get platformFontFamily => CladeFonts.sansFamily;

  static List<String>? get platformFontFallback => CladeFonts.sansFallback;

  static ThemeData build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final palette = isDark ? WarmPalette.dark : WarmPalette.light;
    final fontFamily = CladeFonts.sansFamily;
    final fontFallback = CladeFonts.sansFallback;

    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: palette.primary,
      onPrimary: palette.onPrimary,
      secondary: palette.teal,
      onSecondary: palette.onPrimary,
      error: palette.danger,
      onError: palette.onPrimary,
      surface: palette.canvas,
      onSurface: palette.ink,
      outline: palette.hairline,
      outlineVariant: palette.hairlineSoft,
      surfaceContainerLowest: palette.canvas,
      surfaceContainerLow: palette.surfaceSoft,
      surfaceContainer: palette.surfaceCard,
      surfaceContainerHigh: palette.surfaceStrong,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFallback,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: palette.canvas,
      dividerColor: palette.hairlineSoft,
      dividerTheme: DividerThemeData(
        color: palette.hairlineSoft,
        thickness: 1,
        space: 1,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: const Color(0xFF181715),
          borderRadius: BorderRadius.circular(CladeRadius.tooltip),
          border: Border.all(color: const Color(0xFF2D2B27)),
        ),
        textStyle: TextStyle(
          color: const Color(0xFFFAF9F5),
          fontSize: 12,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFallback,
        ),
        waitDuration: const Duration(milliseconds: 350),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: palette.surfaceSoft,
        selectedColor: palette.primaryWash,
        checkmarkColor: palette.primary,
        side: BorderSide(color: palette.hairline),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CladeRadius.pill),
        ),
        labelStyle: TextStyle(color: palette.ink, fontSize: 12.5),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(CladeRadius.control / 2)),
        checkColor: WidgetStatePropertyAll(palette.onPrimary),
        fillColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? palette.primary : palette.inputBg),
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: palette.canvas,
        headerBackgroundColor: palette.surfaceSoft,
        headerForegroundColor: palette.ink,
        rangePickerBackgroundColor: palette.canvas,
        rangePickerHeaderBackgroundColor: palette.surfaceSoft,
        rangePickerHeaderForegroundColor: palette.ink,
        rangeSelectionBackgroundColor: palette.primaryWash,
        dividerColor: palette.hairlineSoft,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CladeRadius.modal),
          side: BorderSide(color: palette.hairline),
        ),
      ),
      timePickerTheme: TimePickerThemeData(
        backgroundColor: palette.canvas,
        dialBackgroundColor: palette.surfaceSoft,
        dialHandColor: palette.primary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CladeRadius.modal),
          side: BorderSide(color: palette.hairline),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: palette.canvas,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shadowColor: palette.modalShadow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CladeRadius.tile),
          side: BorderSide(color: palette.hairline),
        ),
        textStyle: TextStyle(
          color: palette.ink,
          fontSize: 13.5,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFallback,
        ),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(5),
        radius: const Radius.circular(CladeRadius.full),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) {
            return palette.mutedSoft.withValues(alpha: 0.55);
          }
          return palette.hairline;
        }),
      ),
      splashFactory: InkRipple.splashFactory,
      highlightColor: palette.surfaceSoft.withValues(alpha: 0.6),
      hoverColor: palette.surfaceSoft.withValues(alpha: 0.7),
      extensions: [palette],
      appBarTheme: AppBarTheme(
        backgroundColor: palette.canvas,
        foregroundColor: palette.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        toolbarHeight: 52,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: palette.ink,
          fontSize: 18,
          fontWeight: FontWeight.w400,
          letterSpacing: -0.2,
          fontFamily: CladeFonts.serifFamily,
          fontFamilyFallback: CladeFonts.serifFallback,
        ),
      ),
      cardTheme: CardThemeData(
        color: palette.canvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CladeRadius.card),
          side: BorderSide(color: palette.hairline),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.canvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CladeRadius.modal),
          side: BorderSide(color: palette.hairline),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.inputBg,
        hintStyle: TextStyle(color: palette.mutedSoft, fontSize: 13.5),
        labelStyle: TextStyle(
          color: palette.muted,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        floatingLabelStyle: TextStyle(
          color: palette.primary,
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 13,
          vertical: 11,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(CladeRadius.control),
          borderSide: BorderSide(color: palette.hairline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(CladeRadius.control),
          borderSide: BorderSide(color: palette.hairline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(CladeRadius.control),
          borderSide: BorderSide(color: palette.primary, width: 1.3),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(CladeRadius.control),
          borderSide: BorderSide(color: palette.danger),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: palette.primary,
          foregroundColor: palette.onPrimary,
          disabledBackgroundColor: palette.primaryDisabled,
          disabledForegroundColor: palette.mutedSoft,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          minimumSize: const Size(0, 36),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(CladeRadius.control),
          ),
          textStyle: TextStyle(
            fontWeight: FontWeight.w500,
            fontSize: 13.5,
            fontFamily: fontFamily,
            fontFamilyFallback: fontFallback,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          backgroundColor: palette.surfaceElevated,
          foregroundColor: palette.ink,
          side: BorderSide(color: palette.hairline),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          minimumSize: const Size(0, 36),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(CladeRadius.control),
          ),
          textStyle: TextStyle(
            fontWeight: FontWeight.w500,
            fontSize: 13.5,
            fontFamily: fontFamily,
            fontFamilyFallback: fontFallback,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: palette.muted,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          minimumSize: const Size(0, 34),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(CladeRadius.control),
          ),
          textStyle: TextStyle(
            fontWeight: FontWeight.w500,
            fontSize: 13.5,
            fontFamily: fontFamily,
            fontFamilyFallback: fontFallback,
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: const Color(0xFF181715),
        contentTextStyle: TextStyle(
          color: const Color(0xFFFAF9F5),
          fontSize: 13.5,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFallback,
        ),
        behavior: SnackBarBehavior.floating,
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CladeRadius.tooltip),
          side: const BorderSide(color: Color(0xFF2D2B27)),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: palette.primary,
        inactiveTrackColor: palette.surfaceStrong,
        thumbColor: palette.primary,
        overlayColor: palette.primaryRing,
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
      ),
      textTheme: TextTheme(
        headlineMedium: TextStyle(
          fontFamily: CladeFonts.serifFamily,
          fontFamilyFallback: CladeFonts.serifFallback,
          color: palette.ink,
          fontSize: 28,
          fontWeight: FontWeight.w400,
          height: 1.2,
          letterSpacing: -0.3,
        ),
        headlineSmall: TextStyle(
          fontFamily: CladeFonts.serifFamily,
          fontFamilyFallback: CladeFonts.serifFallback,
          color: palette.ink,
          fontSize: 22,
          fontWeight: FontWeight.w400,
          height: 1.25,
          letterSpacing: -0.25,
        ),
        titleLarge: TextStyle(
          fontFamily: CladeFonts.serifFamily,
          fontFamilyFallback: CladeFonts.serifFallback,
          color: palette.ink,
          fontSize: 20,
          fontWeight: FontWeight.w400,
          letterSpacing: -0.2,
        ),
        titleMedium: TextStyle(
          color: palette.ink,
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
        titleSmall: TextStyle(
          color: palette.muted,
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.2,
        ),
        bodyLarge: TextStyle(
          color: palette.bodyStrong,
          fontSize: 15,
          height: 1.6,
        ),
        bodyMedium: TextStyle(
          color: palette.body,
          fontSize: 14,
          height: 1.55,
        ),
        bodySmall: TextStyle(
          color: palette.muted,
          fontSize: 12.5,
          height: 1.45,
        ),
      ),
    );
  }
}

/// Curated muted terracotta & botanical avatar colors harmonized with Clade's palette.
const List<int> kWarmAvatarColors = [
  0xFFCC785C, // Clade Terracotta
  0xFF5DB8A6, // Clade Teal
  0xFF7B8E78, // Sage
  0xFF6B8196, // Slate Blue
  0xFFD4A017, // Warm Ochre
  0xFF9A7485, // Dusty Mauve
  0xFF7D786F, // Warm Stone
  0xFFA9583E, // Deep Clay
];
