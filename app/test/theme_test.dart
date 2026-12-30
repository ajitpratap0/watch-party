import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/theme/syncroom.dart';
import 'package:watch_party/ui/kernel.dart';

void main() {
  group('formatClock', () {
    test('shows mm:ss under an hour and h:mm:ss after', () {
      expect(formatClock(0), '00:00');
      expect(formatClock(42.9), '00:42');
      expect(formatClock(2538), '42:18');
      expect(formatClock(6840), '1:54:00');
    });

    test('treats bad input as zero', () {
      expect(formatClock(-3), '00:00');
      expect(formatClock(double.nan), '00:00');
    });
  });

  group('SyncRoom theme', () {
    for (final theme in [SyncRoom.dark(), SyncRoom.light()]) {
      final s = theme.colorScheme;
      test('readable action and surface colors in ${s.brightness}', () {
        for (final (fg, bg) in [
          (s.onSurface, s.surface),
          (s.onPrimary, s.primary),
          (s.primary, s.surfaceContainer),
          (s.secondary, s.surface),
          (s.tertiary, s.surface),
          (s.onSurfaceVariant, s.surfaceContainerHighest),
          (s.tertiary, s.surfaceContainer),
          (s.onSurface, s.primaryContainer),
          (s.onSurfaceVariant, s.primaryContainer),
          (s.primary, s.primaryContainer),
          for (final stop in SyncRoom.blush.colors)
            (SyncRoom.darkScheme.onPrimary, stop),
          for (final stop in SyncRoom.night.colors) (Colors.white, stop),
        ]) {
          final l = [fg.computeLuminance(), bg.computeLuminance()]..sort();
          expect(
            (l.last + .05) / (l.first + .05),
            greaterThanOrEqualTo(4.5),
            reason: '$fg on $bg',
          );
        }
      });
      testWidgets('confirmation title contrasts with ${s.brightness} panel', (
        t,
      ) async {
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(
              body: AlertDialog(title: Text('Lock settings?')),
            ),
          ),
        );
        final title = DefaultTextStyle.of(
          t.element(find.text('Lock settings?')),
        ).style;
        final bg = s.surfaceContainerHigh;
        final l = [
          Color.alphaBlend(title.color!, bg).computeLuminance(),
          bg.computeLuminance(),
        ]..sort();
        expect((l.last + .05) / (l.first + .05), greaterThanOrEqualTo(4.5));
      });
    }
    test('uses the design tokens', () {
      final dark = SyncRoom.dark();
      expect(dark.colorScheme.brightness, Brightness.dark);
      expect(dark.colorScheme.primary, const Color(0xFFFF9DB6));
      expect(dark.colorScheme.secondary, const Color(0xFF8CE9D0));
      expect(dark.scaffoldBackgroundColor, const Color(0xFF120B30));
      expect(dark.textTheme.titleLarge?.fontFamily, SyncRoom.heading);
      expect(dark.textTheme.bodyMedium?.fontFamily, SyncRoom.body);
      expect(SyncRoom.light().colorScheme.primary, const Color(0xFFB0214C));
    });
  });

  test('people keep one readable avatar colour', () {
    expect(Kernel.coat('Priya'), same(Kernel.coat(' Priya ')));
    for (final name in ['A', 'B', 'C', 'D']) {
      for (final stop in Kernel.coat(name)) {
        final l = [Kernel.ink.computeLuminance(), stop.computeLuminance()]
          ..sort();
        expect((l.last + .05) / (l.first + .05), greaterThanOrEqualTo(4.5));
      }
    }
  });

  test('every streaming app badge is readable', () {
    for (final app in [StreamingApp.youtube, ...StreamingApp.all]) {
      final l = [
        app.foreground.computeLuminance(),
        app.background.computeLuminance(),
      ]..sort();
      expect(
        (l.last + .05) / (l.first + .05),
        greaterThanOrEqualTo(4.5),
        reason: app.name,
      );
    }
  });
}
