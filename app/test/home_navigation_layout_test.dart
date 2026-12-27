import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/home/home_screen.dart';
import 'package:watch_party/shell/app_shell.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';
import 'support/screens.dart';

void main() {
  testWidgets(
    'Back from Manage and Friends returns to Home before leaving the app',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = phone;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(await figmaScreens()['home']!());
      await tester.pumpAndSettle();
      for (final entry in ['Manage', 'Friends']) {
        await tester.ensureVisible(find.text(entry));
        await tester.tap(find.text(entry));
        await tester.pumpAndSettle();
        expect(find.byType(HomeScreen), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(HomeScreen), findsOneWidget);
      }
      final root = ModalRoute.of(tester.element(find.byType(HomeScreen)))!;
      expect(root.popDisposition, RoutePopDisposition.bubble);
      await tester.tap(find.text('Join with code'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
    },
  );

  testWidgets('wordmark stays on one line at 320dp with double text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(await figmaScreens()['home']!());
    await tester.pumpAndSettle();
    final brand = find.text('SyncRoom');
    final text = tester.renderObject<RenderParagraph>(brand);
    final boxes = text.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: 8),
    );
    expect(boxes.map((box) => box.top).toSet(), hasLength(1));
    expect(
      tester.getSize(find.byTooltip('Profile & settings')).width,
      greaterThanOrEqualTo(48),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('first Home explains playback choices before opening Apps', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = phone;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        SignedInShell(
          api: fakeApi(),
          userName: 'Sam',
          isGuest: false,
          onProfile: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Plays here in SyncRoom').hitTestable(), findsOneWidget);
    expect(find.textContaining('countdown').hitTestable(), findsOneWidget);
    for (final entry in ['YouTube', 'Manage']) {
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
      expect(find.text('Your streaming apps'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('short and wrapped recent room cards share a baseline', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final prefs = await testRecentRooms({
      'ABCDEFGH': 'Show',
      'K7Q2MXAB': 'Friday Movie Night',
    });
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: HomeScreen(
            api: fakeApi(),
            userName: 'Sam',
            isGuest: false,
            onManageApps: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Finder card(String title) => find
        .ancestor(of: find.text(title), matching: find.byType(InkWell))
        .first;
    final first = card('Show');
    final second = card('Friday Movie Night');
    expect(tester.getBottomLeft(first).dy, tester.getBottomLeft(second).dy);
    ImageProvider art(Finder card) => tester
        .widget<Image>(find.descendant(of: card, matching: find.byType(Image)))
        .image;
    final original = art(first);
    expect(original, isNot(art(second)));
    await prefs.rememberRoom('K7Q2MXAB', 'Friday Movie Night');
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(first).dx,
      greaterThan(tester.getTopLeft(second).dx),
    );
    expect(art(first), original);
  });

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
      of: find.text('Join with code'),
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
