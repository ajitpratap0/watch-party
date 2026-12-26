import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/companion_room.dart';

import 'support/screens.dart';

void main() {
  for (final screen in ['create_room', 'room_synced']) {
    testWidgets('$screen keeps room actions usable with large text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(960, 1704);
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(await figmaScreens()[screen]!());
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      if (screen == 'create_room') {
        expect(find.text('Launch watch room').hitTestable(), findsOneWidget);
        expect(find.text('Invite').hitTestable(), findsOneWidget);
      } else {
        expect(find.byTooltip('Sync stats').hitTestable(), findsOneWidget);
        expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final screen in [
    'room_synced',
    'room_resyncing',
    'room_retry',
    'room_back_in_sync',
    'room_companion',
  ]) {
    testWidgets('$screen keeps chat reachable when space is tight', (
      tester,
    ) async {
      // POCO X4 Pro 5G at the default 440 dpi.
      final view = tester.view;
      addTearDown(view.reset);
      view.devicePixelRatio = 2.75;
      view.physicalSize = const Size(2400, 1080);
      view.viewPadding = const FakeViewPadding(top: 75, bottom: 60);
      view.padding = view.viewPadding;
      await tester.pumpWidget(await figmaScreens()[screen]!());
      if (screen == 'room_companion') {
        // This layout fixture represents an already calibrated room.
        tester
            .widget<CompanionPanel>(find.byType(CompanionPanel))
            .session
            .client
            .clock
            .addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
      }
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      final send = find.byTooltip('Send');
      final chat = find.byWidgetPredicate(
        (w) => w is TextField && w.textInputAction == TextInputAction.send,
      );
      expect(send.hitTestable(), findsOneWidget);
      if (screen == 'room_companion') {
        await tester.ensureVisible(find.text('+10'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('+10'));
        await tester.pump();
        expect(find.textContaining('10s ahead'), findsOneWidget);
      }
      await tester.ensureVisible(find.byTooltip('Mute'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Mute').hitTestable(), findsOneWidget);
      await tester.enterText(chat, 'draft');
      for (final landscape in [true, false]) {
        view.physicalSize = landscape
            ? const Size(2400, 1080)
            : const Size(1080, 2400);
        final bottom = landscape ? 520.0 : 880.0;
        view.viewInsets = FakeViewPadding(bottom: bottom);
        view.padding = const FakeViewPadding(top: 75);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('draft'), findsOneWidget);
        expect(send.hitTestable(), findsOneWidget);
        expect(
          tester.getBottomRight(send).dy,
          lessThanOrEqualTo(
            (view.physicalSize.height - bottom) / view.devicePixelRatio,
          ),
        );
        expect(find.byTooltip('Mute'), findsNothing);
      }
      view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Mute'), findsOneWidget);
      if (screen == 'room_companion') {
        expect(find.textContaining('10s ahead'), findsOneWidget);
      }
      expect(find.text('draft'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
