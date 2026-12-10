import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/theme/syncroom.dart';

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
    test('uses the design tokens', () {
      final dark = SyncRoom.dark();
      expect(dark.colorScheme.brightness, Brightness.dark);
      expect(dark.colorScheme.primary, const Color(0xFFB7C4FF));
      expect(dark.colorScheme.secondary, const Color(0xFF4EDEA3));
      expect(dark.scaffoldBackgroundColor, const Color(0xFF11131B));
      expect(dark.textTheme.titleLarge?.fontFamily, SyncRoom.heading);
      expect(dark.textTheme.bodyMedium?.fontFamily, SyncRoom.body);
      expect(SyncRoom.light().colorScheme.primary, const Color(0xFF0037B0));
    });
  });
}
