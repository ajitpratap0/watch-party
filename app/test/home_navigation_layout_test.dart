import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/screens.dart';

void main() {
  testWidgets('code and create actions have equally tall touch targets', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(393, 873);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(await figmaScreens()['home']!());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final join = find.ancestor(
      of: find.text('Jump in'),
      matching: find.byType(PrimaryPill),
    );
    final start = find.ancestor(
      of: find.text('Start party'),
      matching: find.byType(GlassPillButton),
    );
    expect(tester.getSize(join).height, greaterThanOrEqualTo(48));
    expect(tester.getSize(start).height, tester.getSize(join).height);
    final icon = find.descendant(of: start, matching: find.byType(Icon));
    final left = tester.getTopLeft(icon).dx - tester.getTopLeft(start).dx;
    final right =
        tester.getTopRight(start).dx -
        tester.getTopRight(find.text('Start party')).dx;
    expect(left, closeTo(right, 1));
  });

  testWidgets('scrollable tabs end above navigation, even with large text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(await figmaScreens()['home']!());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (final tab in ['Home', 'Friends', 'Apps']) {
      final button = find
          .ancestor(of: find.text(tab), matching: find.byType(InkWell))
          .first;
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final content = find.byType(ListView).first;
      expect(
        tester.getBottomLeft(content).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byType(GlassDock)).dy),
      );
      expect(tester.takeException(), isNull);
    }
  });
}
