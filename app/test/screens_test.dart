import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';
import 'support/screens.dart';

/// Every Figma screen builds at phone size without overflow or errors.
void main() {
  for (final MapEntry(key: name, value: build) in figmaScreens().entries) {
    testWidgets('$name renders', (tester) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(await build());
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });
  }
}
