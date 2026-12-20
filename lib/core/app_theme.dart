import 'package:flutter/material.dart';

/// ForeverNote-specific colors that do not exist in [ColorScheme].
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.paper,
    required this.surface,
    required this.surfaceMuted,
    required this.ink,
    required this.inkMuted,
    required this.accent,
    required this.divider,
    required this.sidebar,
    required this.highlight,
  });

  final Color paper;
  final Color surface;
  final Color surfaceMuted;
  final Color ink;
  final Color inkMuted;
  final Color accent;
  final Color divider;
  final Color sidebar;
  final Color highlight;

  static const AppPalette light = AppPalette(
    paper: Color(0xFFF7F3EB),
    surface: Color(0xFFFFFDF8),
    surfaceMuted: Color(0xFFF0EBE1),
    ink: Color(0xFF211F1B),
    inkMuted: Color(0xFF655E52),
    accent: Color(0xFF9A4D26),
    divider: Color(0xFFE5DED2),
    sidebar: Color(0xFFF2EDE4),
    highlight: Color(0xFFE7F0EA),
  );

  static const AppPalette dark = AppPalette(
    paper: Color(0xFF141311),
    surface: Color(0xFF1D1B18),
    surfaceMuted: Color(0xFF26231F),
    ink: Color(0xFFEDE7DB),
    inkMuted: Color(0xFFA49C8E),
    accent: Color(0xFFE0A176),
    divider: Color(0xFF322D27),
    sidebar: Color(0xFF191714),
    highlight: Color(0xFF22352F),
  );

  @override
  AppPalette copyWith({
    Color? paper,
    Color? surface,
    Color? surfaceMuted,
    Color? ink,
    Color? inkMuted,
    Color? accent,
    Color? divider,
    Color? sidebar,
    Color? highlight,
  }) {
    return AppPalette(
      paper: paper ?? this.paper,
      surface: surface ?? this.surface,
      surfaceMuted: surfaceMuted ?? this.surfaceMuted,
      ink: ink ?? this.ink,
      inkMuted: inkMuted ?? this.inkMuted,
      accent: accent ?? this.accent,
      divider: divider ?? this.divider,
      sidebar: sidebar ?? this.sidebar,
      highlight: highlight ?? this.highlight,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) {
      return this;
    }
    return AppPalette(
      paper: Color.lerp(paper, other.paper, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceMuted: Color.lerp(surfaceMuted, other.surfaceMuted, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      highlight: Color.lerp(highlight, other.highlight, t)!,
    );
  }
}

extension AppPaletteContext on BuildContext {
  AppPalette get palette => Theme.of(this).extension<AppPalette>()!;

  TextTheme get texts => Theme.of(this).textTheme;
}

class AppTheme {
  const AppTheme._();

  static const Color _primary = Color(0xFF1F5C4D);
  static const Color _primaryDark = Color(0xFF8AC7B2);

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final palette = isDark ? AppPalette.dark : AppPalette.light;
    final primary = isDark ? _primaryDark : _primary;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: _primary,
          brightness: brightness,
        ).copyWith(
          primary: primary,
          onPrimary: isDark ? const Color(0xFF10231D) : Colors.white,
          secondary: palette.accent,
          onSecondary: isDark ? const Color(0xFF241108) : Colors.white,
          surface: palette.surface,
          onSurface: palette.ink,
          surfaceContainerHighest: palette.surfaceMuted,
          outline: palette.divider,
        );

    final baseText = ThemeData(
      brightness: brightness,
      useMaterial3: true,
      fontFamily: 'Inter',
    ).textTheme;

    TextStyle serif(TextStyle? style, {FontWeight weight = FontWeight.w500}) {
      return (style ?? const TextStyle()).copyWith(
        fontFamily: 'Lora',
        fontWeight: weight,
        color: palette.ink,
        letterSpacing: -0.2,
      );
    }

    final textTheme = baseText
        .apply(
          fontFamily: 'Inter',
          bodyColor: palette.ink,
          displayColor: palette.ink,
        )
        .copyWith(
          displayLarge: serif(baseText.displayLarge, weight: FontWeight.w600),
          displayMedium: serif(baseText.displayMedium, weight: FontWeight.w600),
          displaySmall: serif(baseText.displaySmall, weight: FontWeight.w500),
          headlineLarge: serif(baseText.headlineLarge),
          headlineMedium: serif(baseText.headlineMedium),
          headlineSmall: serif(baseText.headlineSmall),
          titleLarge: serif(baseText.titleLarge, weight: FontWeight.w600),
          titleMedium: baseText.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
            letterSpacing: -0.1,
          ),
          titleSmall: baseText.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
          ),
          bodyLarge: baseText.bodyLarge?.copyWith(height: 1.55),
          bodyMedium: baseText.bodyMedium?.copyWith(height: 1.5),
          labelLarge: baseText.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
          ),
          labelSmall: baseText.labelSmall?.copyWith(
            letterSpacing: 0.6,
            fontWeight: FontWeight.w600,
          ),
        );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: palette.paper,
      fontFamily: 'Inter',
      textTheme: textTheme,
      extensions: <ThemeExtension<dynamic>>[palette],
      dividerColor: palette.divider,
      splashFactory: InkSparkle.splashFactory,
      visualDensity: VisualDensity.standard,
      iconTheme: IconThemeData(color: palette.inkMuted, size: 20),
      appBarTheme: AppBarTheme(
        backgroundColor: palette.paper,
        foregroundColor: palette.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: textTheme.titleLarge,
      ),
      cardTheme: CardThemeData(
        color: palette.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: palette.divider),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: palette.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: palette.divider),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.surfaceMuted.withValues(alpha: 0.55),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: palette.divider),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: palette.divider),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: primary, width: 1.4),
        ),
        hintStyle: TextStyle(color: palette.inkMuted),
        labelStyle: TextStyle(color: palette.inkMuted),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: isDark ? const Color(0xFF10231D) : Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: palette.ink,
          side: BorderSide(color: palette.divider),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: primary,
          textStyle: textTheme.labelLarge,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isDark ? palette.surfaceMuted : palette.ink,
        contentTextStyle: TextStyle(
          color: isDark ? palette.ink : palette.surface,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: palette.ink,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: TextStyle(color: palette.surface, fontSize: 12),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStatePropertyAll(
          palette.inkMuted.withValues(alpha: 0.35),
        ),
        radius: const Radius.circular(8),
        thickness: const WidgetStatePropertyAll(6),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: palette.surfaceMuted,
        selectedColor: palette.highlight,
        side: BorderSide(color: palette.divider),
        labelStyle: TextStyle(color: palette.ink, fontSize: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      ),
    );
  }
}
