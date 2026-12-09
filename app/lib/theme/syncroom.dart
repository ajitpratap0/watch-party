import 'package:material_ui/material_ui.dart';

/// SyncRoom design system: tokens and the app themes built from them.
///
/// Source: the SyncRoom design export (syncroom_design_system.md). Dark is
/// the default; light exists for system light mode.
abstract final class SyncRoom {
  static const heading = 'SpaceGrotesk';
  static const body = 'NunitoSans';
  static const mono = 'RobotoMono';

  // Shapes.
  static const radiusLg = 12.0;
  static const radiusXl = 16.0;
  static const radius2xl = 24.0;
  static const radius3xl = 28.0;

  // Spacing.
  static const pageMargin = 16.0;
  static const gutterSm = 8.0;
  static const gutterMd = 12.0;
  static const gutterLg = 16.0;
  static const gutterXl = 24.0;
  static const section = 28.0;

  /// Brand mint, used for live and synced indicators in both modes.
  static const mint = Color(0xFF10B981);

  static const darkScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFFB7C4FF),
    onPrimary: Color(0xFF002682),
    primaryContainer: Color(0xFF1D4ED8),
    onPrimaryContainer: Color(0xFFCAD3FF),
    secondary: Color(0xFF4EDEA3),
    onSecondary: Color(0xFF003824),
    secondaryContainer: Color(0xFF00A572),
    onSecondaryContainer: Color(0xFF002114),
    tertiary: Color(0xFFFFB59C),
    onTertiary: Color(0xFF5C1900),
    tertiaryContainer: Color(0xFFA73400),
    onTertiaryContainer: Color(0xFFFFC9B7),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFDAD6),
    surface: Color(0xFF11131B),
    onSurface: Color(0xFFE2E1ED),
    surfaceDim: Color(0xFF11131B),
    surfaceBright: Color(0xFF373942),
    surfaceContainerLowest: Color(0xFF0C0E16),
    surfaceContainerLow: Color(0xFF1A1B23),
    surfaceContainer: Color(0xFF1E1F27),
    surfaceContainerHigh: Color(0xFF282932),
    surfaceContainerHighest: Color(0xFF33343D),
    onSurfaceVariant: Color(0xFFC4C5D7),
    outline: Color(0xFF8E90A0),
    outlineVariant: Color(0xFF434655),
    inverseSurface: Color(0xFFE2E1ED),
    onInverseSurface: Color(0xFF2E3039),
    inversePrimary: Color(0xFF2151DA),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
  );

  static const lightScheme = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF0037B0),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFF1D4ED8),
    onPrimaryContainer: Color(0xFFCAD3FF),
    secondary: Color(0xFF006C49),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFF6CF8BB),
    onSecondaryContainer: Color(0xFF00714D),
    tertiary: Color(0xFF7F2500),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFA73400),
    onTertiaryContainer: Color(0xFFFFC9B7),
    error: Color(0xFFBA1A1A),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF93000A),
    surface: Color(0xFFFAF8FF),
    onSurface: Color(0xFF1A1B23),
    surfaceDim: Color(0xFFD9D9E5),
    surfaceBright: Color(0xFFFAF8FF),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFF3F2FE),
    surfaceContainer: Color(0xFFEDEDF9),
    surfaceContainerHigh: Color(0xFFE8E7F3),
    surfaceContainerHighest: Color(0xFFE2E1ED),
    onSurfaceVariant: Color(0xFF434655),
    outline: Color(0xFF747686),
    outlineVariant: Color(0xFFC4C5D7),
    inverseSurface: Color(0xFF2E3039),
    onInverseSurface: Color(0xFFF0F0FB),
    inversePrimary: Color(0xFFB7C4FF),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
  );

  static TextStyle _t(
    String family,
    double size,
    FontWeight weight,
    double lineHeight,
    double letterSpacing,
  ) => TextStyle(
    fontFamily: family,
    fontSize: size,
    fontWeight: weight,
    height: lineHeight / size,
    letterSpacing: letterSpacing,
  );

  /// The design's type scale mapped onto Material's text theme.
  static final textTheme = TextTheme(
    displayLarge: _t(heading, 40, FontWeight.w700, 46, -0.5),
    displayMedium: _t(heading, 28, FontWeight.w700, 34, -0.3),
    headlineLarge: _t(heading, 32, FontWeight.w700, 38, -0.25),
    headlineMedium: _t(heading, 22, FontWeight.w700, 28, -0.2),
    titleLarge: _t(heading, 18, FontWeight.w600, 24, -0.1),
    titleMedium: _t(heading, 16, FontWeight.w600, 22, 0),
    bodyLarge: _t(body, 16, FontWeight.w400, 24, 0),
    bodyMedium: _t(body, 14, FontWeight.w400, 20, 0),
    bodySmall: _t(body, 12, FontWeight.w500, 16, 0.1),
    labelLarge: _t(body, 14, FontWeight.w700, 20, 0.1),
    labelMedium: _t(body, 12, FontWeight.w700, 16, 0.2),
    labelSmall: _t(body, 11, FontWeight.w700, 14, 0.3),
  );

  /// Tabular style for sync timers, room codes and viewer counts.
  static TextStyle monoSmall(Color color) => TextStyle(
    fontFamily: mono,
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 16 / 12,
    color: color,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  static ThemeData dark() => _theme(darkScheme);
  static ThemeData light() => _theme(lightScheme);

  static ThemeData _theme(ColorScheme scheme) {
    final text = textTheme.apply(
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    );
    const pill = StadiumBorder();
    return ThemeData(
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      fontFamily: body,
      textTheme: text,
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: text.titleLarge,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: pill,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 24),
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: pill,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 24),
          side: BorderSide(color: scheme.outlineVariant),
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(shape: pill, textStyle: text.labelLarge),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusXl),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusXl),
          borderSide: BorderSide(color: scheme.primary),
        ),
      ),
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerLow,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius2xl),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: pill,
        side: BorderSide.none,
        backgroundColor: scheme.surfaceContainerHigh,
        labelStyle: text.labelMedium,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(radius3xl)),
        ),
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.secondary,
      ),
    );
  }
}

/// Playback position as `mm:ss`, or `h:mm:ss` from an hour on, like the
/// design's `00:42:18` sync timer.
String formatClock(double seconds) {
  final total = seconds.isFinite && seconds > 0 ? seconds.floor() : 0;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}
