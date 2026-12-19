import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/room_full_view.dart';

import 'support/screens.dart';
import 'support/harness.dart';

void main() {
  for (final size in [
    const Size(320, 568),
    const Size(393, 873),
    const Size(873, 393),
  ]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      for (final entry in {
        ...figmaScreens(),
        'full': () async => app(
          await testPrefs(),
          const RoomFullView(
            title: 'A very long Friday movie night party title',
          ),
        ),
      }.entries) {
        testWidgets('${entry.key} ${size.width} x ${size.height} text $scale', (
          tester,
        ) async {
          tester.view.physicalSize = size * 3;
          tester.view.devicePixelRatio = 3;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pumpWidget(await entry.value());
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.takeException(), isNull);
          final action = switch (entry.key) {
            'full' => 'Back',
            'room_retry' => 'Resync now',
            _ => null,
          };
          if (action != null) {
            await tester.ensureVisible(find.text(action));
            await tester.pumpAndSettle();
            expect(find.text(action).hitTestable(), findsOneWidget);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
    }
  }
}
