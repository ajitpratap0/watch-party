import 'package:material_ui/material_ui.dart';

/// The Yapcorn palette, taken from the logo. Pink marks actions, butter marks
/// warnings and extras, and violet is the light in the room. Mint is the one
/// colour from outside the logo: it only ever means live or in sync.
/// The class keeps its first name because every screen refers to it.
abstract final class SyncRoom {
  static const heading = 'Outfit';
  static const body = 'NunitoSans';
  static const mono = 'RobotoMono';

  // Shapes.
  static const radiusLg = 14.0;
  static const radiusXl = 20.0;
  static const radius2xl = 28.0;
  static const radius3xl = 36.0;

  // Spacing.
  static const pageMargin = 20.0;
  static const gutterSm = 8.0;
  static const gutterMd = 12.0;
  static const gutterLg = 16.0;
  static const gutterXl = 24.0;
  static const section = 28.0;

  /// Brand mint, used for live and synced indicators in both modes.
  static const mint = Color(0xFF10B981);

  /// The icon's background, for the few surfaces that carry the brand.
  static const night = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF3A1ABA), Color(0xFF6A2FE8)],
  );

  /// Where the two friends overlap in the logo. Text on it is [ColorScheme.onPrimary].
  static const blush = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFFFB59A), Color(0xFFFF8DB6)],
  );

  static const darkScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFFFF9DB6),
    onPrimary: Color(0xFF2A1247),
    primaryContainer: Color(0xFF4428B4),
    onPrimaryContainer: Color(0xFFFFD9E3),
    secondary: Color(0xFF8CE9D0),
    onSecondary: Color(0xFF00382D),
    secondaryContainer: Color(0xFF14504A),
    onSecondaryContainer: Color(0xFFB2F7E4),
    tertiary: Color(0xFFFFD8A0),
    onTertiary: Color(0xFF3A2300),
    tertiaryContainer: Color(0xFF5C3F1C),
    onTertiaryContainer: Color(0xFFFFECCF),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFDAD6),
    surface: Color(0xFF120B30),
    onSurface: Color(0xFFFFF8EC),
    surfaceDim: Color(0xFF120B30),
    surfaceBright: Color(0xFF43358A),
    surfaceContainerLowest: Color(0xFF0C0724),
    surfaceContainerLow: Color(0xFF1C1346),
    surfaceContainer: Color(0xFF231A55),
    surfaceContainerHigh: Color(0xFF2D2267),
    surfaceContainerHighest: Color(0xFF3A2E7A),
    onSurfaceVariant: Color(0xFFC6BDEA),
    outline: Color(0xFF8E82C4),
    outlineVariant: Color(0xFF463A85),
    inverseSurface: Color(0xFFFFF8EC),
    onInverseSurface: Color(0xFF2A1247),
    inversePrimary: Color(0xFFB0214C),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
  );

  static const lightScheme = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFFB0214C),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFFFD9E3),
    onPrimaryContainer: Color(0xFF3F0018),
    secondary: Color(0xFF00634F),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFB6F4DE),
    onSecondaryContainer: Color(0xFF00382D),
    tertiary: Color(0xFF7A4600),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFFFE3BD),
    onTertiaryContainer: Color(0xFF2A1700),
    error: Color(0xFFAF2430),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF590017),
    surface: Color(0xFFFFFBF6),
    onSurface: Color(0xFF2A1247),
    surfaceDim: Color(0xFFE3D9EC),
    surfaceBright: Color(0xFFFFFBF6),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFF9F3FC),
    surfaceContainer: Color(0xFFF3EBFA),
    surfaceContainerHigh: Color(0xFFEDE3F6),
    surfaceContainerHighest: Color(0xFFE6DBF2),
    onSurfaceVariant: Color(0xFF564A73),
    outline: Color(0xFF776B96),
    outlineVariant: Color(0xFFD5C9E6),
    inverseSurface: Color(0xFF2D2267),
    onInverseSurface: Color(0xFFFFF8EC),
    inversePrimary: Color(0xFFFF9DB6),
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
    headlineLarge: _t(heading, 32, FontWeight.w700, 38, -0.6),
    headlineMedium: _t(heading, 24, FontWeight.w700, 30, -0.4),
    headlineSmall: _t(heading, 21, FontWeight.w700, 27, -0.2),
    titleLarge: _t(heading, 19, FontWeight.w700, 24, -0.2),
    titleMedium: _t(heading, 16, FontWeight.w600, 22, 0),
    bodyLarge: _t(body, 16, FontWeight.w400, 24, 0),
    bodyMedium: _t(body, 14, FontWeight.w400, 20, 0),
    bodySmall: _t(body, 12, FontWeight.w500, 16, 0.1),
    labelLarge: _t(body, 14, FontWeight.w700, 20, 0.1),
    labelMedium: _t(body, 12, FontWeight.w700, 16, 0.2),
    labelSmall: _t(body, 11, FontWeight.w700, 14, 0.3),
  );

  /// Fixed-width style for room codes and timers.
  static TextStyle monoSmall(Color color) => TextStyle(
    fontFamily: mono,
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 16 / 12,
    color: color,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  /// Counts and states: the heading face with figures of equal width.
  static TextStyle label(Color color) => TextStyle(
    fontFamily: heading,
    fontSize: 12,
    fontWeight: FontWeight.w600,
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
    const action = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(999)),
    );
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
          shape: action,
          minimumSize: const Size(48, 50),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: action,
          minimumSize: const Size(48, 50),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          side: BorderSide(color: scheme.outlineVariant),
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: action,
          textStyle: text.labelLarge,
          minimumSize: const Size(48, 48),
        ),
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
        shape: const StadiumBorder(),
        side: BorderSide.none,
        backgroundColor: scheme.surfaceContainerHigh,
        labelStyle: text.labelMedium,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius3xl),
        ),
        titleTextStyle: text.headlineSmall,
        contentTextStyle: text.bodyLarge,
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
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(radiusXl)),
        ),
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
