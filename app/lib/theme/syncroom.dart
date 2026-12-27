import 'package:material_ui/material_ui.dart';

/// Apricot marks actions, mint marks live state and lilac highlights
/// supporting controls. Both modes use the same semantic roles.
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
  static const pageMargin = 20.0;
  static const gutterSm = 8.0;
  static const gutterMd = 12.0;
  static const gutterLg = 16.0;
  static const gutterXl = 24.0;
  static const section = 28.0;

  /// Brand mint, used for live and synced indicators in both modes.
  static const mint = Color(0xFF10B981);

  static const darkScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFFFFB477),
    onPrimary: Color(0xFF281308),
    primaryContainer: Color(0xFF573424),
    onPrimaryContainer: Color(0xFFFFDBC4),
    secondary: Color(0xFF8CE4CB),
    onSecondary: Color(0xFF00382D),
    secondaryContainer: Color(0xFF164C40),
    onSecondaryContainer: Color(0xFFA9F5DD),
    tertiary: Color(0xFFC6B6FF),
    onTertiary: Color(0xFF2F2356),
    tertiaryContainer: Color(0xFF493B70),
    onTertiaryContainer: Color(0xFFEBE3FF),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF93000A),
    onErrorContainer: Color(0xFFFFDAD6),
    surface: Color(0xFF0F0D1B),
    onSurface: Color(0xFFFFF8EF),
    surfaceDim: Color(0xFF0F0D1B),
    surfaceBright: Color(0xFF39354B),
    surfaceContainerLowest: Color(0xFF0B0915),
    surfaceContainerLow: Color(0xFF1C192C),
    surfaceContainer: Color(0xFF211E32),
    surfaceContainerHigh: Color(0xFF2B263D),
    surfaceContainerHighest: Color(0xFF39344B),
    onSurfaceVariant: Color(0xFFBCB9D0),
    outline: Color(0xFF9A92AE),
    outlineVariant: Color(0xFF4B435E),
    inverseSurface: Color(0xFFFFF8EF),
    onInverseSurface: Color(0xFF282334),
    inversePrimary: Color(0xFF91400C),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
  );

  static const lightScheme = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF91400C),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFFFDEC7),
    onPrimaryContainer: Color(0xFF391701),
    secondary: Color(0xFF00634F),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFB6F4DE),
    onSecondaryContainer: Color(0xFF00382D),
    tertiary: Color(0xFF59428C),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFEAE1FF),
    onTertiaryContainer: Color(0xFF2F2356),
    error: Color(0xFFAF2430),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFFDAD6),
    onErrorContainer: Color(0xFF590017),
    surface: Color(0xFFFFFAF6),
    onSurface: Color(0xFF211B2D),
    surfaceDim: Color(0xFFE5DBD7),
    surfaceBright: Color(0xFFFFFAF6),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFF9F1EE),
    surfaceContainer: Color(0xFFF4EBE8),
    surfaceContainerHigh: Color(0xFFEFE5E2),
    surfaceContainerHighest: Color(0xFFE9DFDF),
    onSurfaceVariant: Color(0xFF574F63),
    outline: Color(0xFF776E80),
    outlineVariant: Color(0xFFD3C8CE),
    inverseSurface: Color(0xFF292537),
    onInverseSurface: Color(0xFFFFF8EF),
    inversePrimary: Color(0xFFFFB477),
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
    headlineLarge: _t(heading, 32, FontWeight.w700, 36, -1.1),
    headlineMedium: _t(heading, 24, FontWeight.w700, 30, -0.6),
    headlineSmall: _t(heading, 21, FontWeight.w700, 27, -0.4),
    titleLarge: _t(heading, 19, FontWeight.w700, 24, -0.4),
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
    const action = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(18)),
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
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: action,
          minimumSize: const Size(48, 50),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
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
