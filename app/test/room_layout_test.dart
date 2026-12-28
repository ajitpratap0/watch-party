import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';

import 'support/harness.dart';
import 'support/screens.dart';

void main() {
  void narrowWithLargeText(WidgetTester tester) {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  testWidgets('companion time adjustments announce units and direction', (
    tester,
  ) async {
    await tester.pumpWidget(await figmaScreens()['room_companion']!());
    await tester.ensureVisible(find.text('Manual time'));
    await tester.pump();
    await tester.tap(find.text('Manual time'));
    await tester.pump();
    for (final (step, label) in [
      ('−10', 'Subtract 10 seconds from your manual time'),
      ('−1', 'Subtract 1 second from your manual time'),
      ('+1', 'Add 1 second to your manual time'),
      ('+10', 'Add 10 seconds to your manual time'),
    ]) {
      final control = find.widgetWithText(TextButton, step);
      await tester.ensureVisible(control);
      await tester.pump();
      final node = tester.getSemantics(control);
      expect(node.label, label);
      expect(node.flagsCollection.isButton, isTrue);
    }
    await tester.tap(find.text('+10'));
    await tester.pump();
    expect(find.textContaining('10s ahead'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'manual editor stays accessible above the keyboard when the room hides media',
    (tester) async {
      narrowWithLargeText(tester);
      await tester.pumpWidget(await figmaScreens()['room_companion']!());
      final manual = find.text('Manual time');
      await tester.ensureVisible(manual);
      await tester.pump();
      await tester.tap(manual);
      await tester.pump();
      final edit = find.byTooltip('Edit manual time');
      await tester.ensureVisible(edit);
      await tester.pump();
      expect(tester.getSize(edit).shortestSide, greaterThanOrEqualTo(48));
      await tester.tap(edit);
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, '4218');
      tester.view.viewInsets = const FakeViewPadding(bottom: 344);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('my-clock')), findsNothing);
      expect(
        tester
            .getSemantics(find.text('Preview 42:18'))
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      final use = find.text('Use time');
      await tester.ensureVisible(use);
      await tester.pumpAndSettle();
      expect(use.hitTestable(), findsOneWidget);
      expect(tester.getBottomRight(use).dy, lessThanOrEqualTo(224));
      await tester.tap(use);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.textContaining('Start 3-2-1'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('companion pause and voice join have full touch targets', (
    tester,
  ) async {
    await tester.pumpWidget(await figmaScreens()['room_companion']!());
    final room = tester.widget<RoomView>(find.byType(RoomView));
    room.voice!.status.value = VoiceStatus.off;
    await tester.pump();
    final pause = find.byTooltip('Pause room clock');
    expect(tester.getSize(pause).shortestSide, greaterThanOrEqualTo(48));
    for (final action in [pause, find.text('Join voice')]) {
      await tester.ensureVisible(action);
      await tester.pump();
      expect(action.hitTestable(), findsOneWidget);
      expect(
        tester.getSemantics(action).rect.shortestSide,
        greaterThanOrEqualTo(48),
        reason: action.toString(),
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a narrow host can read voice status and use both actions at double text',
    (tester) async {
      narrowWithLargeText(tester);
      await tester.pumpWidget(await figmaScreens()['room_companion']!());
      final room = tester.widget<RoomView>(find.byType(RoomView));
      room.voice!.status.value = VoiceStatus.off;
      await tester.pump();
      final status = find.text('VOICE • 2');
      expect(
        tester.renderObject<RenderParagraph>(status).didExceedMaxLines,
        isFalse,
      );
      for (final action in [
        find.text('Join voice'),
        find.byTooltip('Pass remote'),
      ]) {
        await tester.ensureVisible(action);
        await tester.pump();
        expect(action.hitTestable(), findsOneWidget);
      }
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'quick reactions stay together on a narrow screen at double text',
    (tester) async {
      narrowWithLargeText(tester);
      await tester.pumpWidget(await figmaScreens()['room_synced']!());
      final first = tester.getCenter(find.byTooltip('Heart reaction')).dy;
      for (final name in ['Heart', 'Laugh', 'Fire', 'Celebrate', 'Thumbs up']) {
        final control = find.byTooltip('$name reaction');
        expect(tester.getCenter(control).dy, first);
        expect(control.hitTestable(), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'guest can still read the latest room update above a tall keyboard',
    (tester) async {
      narrowWithLargeText(tester);
      await tester.pumpWidget(await figmaScreens()['room_synced']!());
      final chat = find.byWidgetPredicate(
        (w) => w is TextField && w.textInputAction == TextInputAction.send,
      );
      await tester.enterText(chat, 'Draft');
      tester.view.viewInsets = const FakeViewPadding(bottom: 344);
      await tester.pumpAndSettle();
      expect(find.text('Rohan joined the room').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Mute').hitTestable(), findsOneWidget);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Leave room').hitTestable(), findsOneWidget);
      expect(find.text('Draft'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final fixture in ['room_synced', 'room_companion']) {
    testWidgets('host editor stays usable over a tall keyboard in $fixture', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(await figmaScreens()[fixture]!());
      final room = tester.widget<RoomView>(find.byType(RoomView));
      final session = room.session as FakeSession;
      final shareTitle = fixture == 'room_companion';
      session.show(
        members: session.members,
        me: session.me!,
        host: session.me!.id,
        state: shareTitle ? PlaybackState.empty : session.state,
      );
      await tester.pump();
      if (shareTitle) {
        final choose = find.text('Choose Netflix title');
        await tester.ensureVisible(choose);
        await tester.pump();
        await tester.tap(choose);
        await tester.pumpAndSettle();
        final title = find.descendant(
          of: find.byKey(const ValueKey('title-netflix')),
          matching: find.byType(TextField),
        );
        await tester.enterText(title, 'Synthetic draft');
        tester.view.viewInsets = const FakeViewPadding(bottom: 344);
        await tester.pumpAndSettle();
        await tester.ensureVisible(title);
        await tester.pumpAndSettle();
        expect(title.hitTestable(), findsOneWidget);
        expect(tester.getBottomRight(title).dy, lessThanOrEqualTo(224));
        expect(find.text('Synthetic draft'), findsOneWidget);
        await tester.ensureVisible(find.text('Share title'));
        await tester.pumpAndSettle();
        expect(find.text('Share title').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        return;
      }
      final editor = find.byWidgetPredicate(
        (w) => w is TextField && w.controller == room.videoInput,
      );
      final submit = find.byTooltip('Play for everyone');
      await tester.ensureVisible(editor);
      await tester.enterText(editor, 'Synthetic draft');
      tester.view.viewInsets = const FakeViewPadding(bottom: 344);
      await tester.pumpAndSettle();
      expect(editor.hitTestable(), findsOneWidget);
      expect(submit.hitTestable(), findsOneWidget);
      expect(tester.getBottomRight(editor).dy, lessThanOrEqualTo(224));
      expect(
        tester.getBottomRight(editor).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byTooltip('Send')).dy),
      );
      expect(find.byTooltip('Mute').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: editor, matching: find.byType(EditableText)),
            )
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(room.videoInput.text, 'Synthetic draft');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'sync live region announces phases without reading every second',
    (tester) async {
      await tester.pumpWidget(await figmaScreens()['room_synced']!());
      final room = tester.widget<RoomView>(find.byType(RoomView));
      final health = room.health as ValueNotifier<SyncHealth>;
      int? id;
      for (final (phase, drift, announcement) in [
        (SyncPhase.synced, .1, 'Synced'),
        (SyncPhase.syncing, -2.0, 'Syncing'),
        (SyncPhase.syncing, -3.0, 'Syncing'),
        (SyncPhase.stuck, -4.0, 'Out of sync'),
        (SyncPhase.recovered, .2, 'Back in sync'),
        (SyncPhase.synced, .1, 'Synced'),
      ]) {
        health.value = SyncHealth(phase, drift: drift);
        await tester.pump();
        final node = tester.getSemantics(find.bySemanticsLabel(announcement));
        id ??= node.id;
        expect(node.id, id);
        expect(node.flagsCollection.isLiveRegion, isTrue);
        expect(node.label, announcement);
        if (phase == SyncPhase.syncing) {
          final offset = '${drift.abs().round()}s behind';
          expect(find.textContaining(offset), findsOneWidget);
          final detail = tester.getSemantics(find.bySemanticsLabel(offset));
          expect(detail.flagsCollection.isLiveRegion, isFalse);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final size in [const Size(320, 568), const Size(873, 393)]) {
    testWidgets('live controls remain reachable at double text size $size', (
      tester,
    ) async {
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(await figmaScreens()['room_retry']!());
      await tester.ensureVisible(find.text('Resync now'));
      await tester.pumpAndSettle();
      expect(find.text('Resync now').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Mute').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.view.viewInsets = FakeViewPadding(bottom: (size.height - 224) * 3);
      await tester.pump();
      expect(find.byTooltip('Mute').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('loss of calibration removes stale recovery immediately', (
    tester,
  ) async {
    await tester.pumpWidget(await figmaScreens()['room_retry']!());
    expect(find.text('Resync now'), findsOneWidget);
    final room = tester.widget<RoomView>(find.byType(RoomView));
    final session = room.session as FakeSession;
    session.client.clock.reset();
    session.show(
      members: session.members,
      me: session.me!,
      host: session.hostId!,
    );
    await tester.pump();
    expect(find.text('Calibrating clock…'), findsOneWidget);
    expect(find.text('Resync now'), findsNothing);
    expect(find.textContaining('behind'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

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
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      final send = find.byTooltip('Send');
      final chat = find.byWidgetPredicate(
        (w) => w is TextField && w.textInputAction == TextInputAction.send,
      );
      expect(send.hitTestable(), findsOneWidget);
      if (screen == 'room_companion') {
        await tester.ensureVisible(find.text('Manual time'));
        await tester.pump();
        await tester.tap(find.text('Manual time'));
        await tester.pump();
        await tester.ensureVisible(find.text('+10'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('+10'));
        await tester.pump();
        expect(find.textContaining('10s ahead'), findsOneWidget);
      }
      final mute = find.byTooltip('Mute');
      expect(tester.getSize(mute).shortestSide, greaterThanOrEqualTo(48));
      expect(
        tester.getSize(find.byTooltip('Leave voice')).shortestSide,
        greaterThanOrEqualTo(48),
      );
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
        expect(mute.hitTestable(), findsOneWidget);
        for (final label in ['Mute', 'Unmute']) {
          await tester.tap(
            find.byTooltip(label),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          expect(
            tester
                .widget<EditableText>(
                  find.descendant(
                    of: chat,
                    matching: find.byType(EditableText),
                  ),
                )
                .focusNode
                .hasFocus,
            isTrue,
          );
          expect(find.text('draft'), findsOneWidget);
        }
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
