import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/room_full_view.dart';

import 'support/harness.dart';

void main() {
  testWidgets('a full room announces capacity and waits for an explicit exit', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    var exits = 0;
    await tester.pumpWidget(
      app(
        await testPrefs(),
        RoomFullView(
          title: 'Friday night at the cinema',
          onBack: () => exits++,
        ),
      ),
    );
    final heading = find.textContaining('This party is full');
    expect(tester.getSemantics(heading).flagsCollection.isLiveRegion, isTrue);
    expect(find.textContaining('Friday night at the cinema'), findsOneWidget);
    expect(find.textContaining('Reopen the invite'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    expect(exits, 0);
    final back = find.text('Back');
    await tester.ensureVisible(back);
    await tester.tap(back);
    expect(exits, 1);
    expect(tester.takeException(), isNull);
  });
}
