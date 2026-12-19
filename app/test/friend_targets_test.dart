import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/screens.dart';

Future<Finder> revealAction(WidgetTester tester, String label) async {
  final action = switch (label) {
    'Copy code' || 'Decline' || 'Remove friend' => find.byTooltip(label),
    'Accept' || 'Join' => find.widgetWithText(FilledButton, label),
    _ => find.widgetWithText(GlassPillButton, label),
  };
  if (action.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      action,
      150,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(action.first);
  await tester.pump();
  return action.first;
}

void main() {
  for (final width in [320.0, 390.0]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'Friends actions have full touch areas at $width and $scale',
        (tester) async {
          tester.view.physicalSize = Size(width * 3, 873 * 3);
          tester.view.devicePixelRatio = 3;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pumpWidget(await figmaScreens()['friends']!());
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump(const Duration(milliseconds: 300));
          for (final label in [
            'Copy code',
            'Add friend',
            'Decline',
            'Accept',
            'Join',
            'Remove friend',
            'Cancel',
            'Copy invite',
          ]) {
            final action = await revealAction(tester, label);
            final size = tester.getSize(action);
            expect(size.width, greaterThanOrEqualTo(48), reason: label);
            expect(size.height, greaterThanOrEqualTo(48), reason: label);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
  testWidgets('copy and add activate at the edge of their full target', (
    tester,
  ) async {
    final copies = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copies.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(await figmaScreens()['friends']!());
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    for (final label in ['Copy code', 'Add friend']) {
      final action = await revealAction(tester, label);
      final rect = tester.getRect(action);
      await tester.tapAt(Offset(rect.left + 1, rect.center.dy));
      await tester.pump();
      if (label == 'Copy code') {
        expect(copies, ['K7Q2MXA']);
        await tester.tap(action);
        await tester.pump();
        expect(copies, ['K7Q2MXA', 'K7Q2MXA']);
      }
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('Send request'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
