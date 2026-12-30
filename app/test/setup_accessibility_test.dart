import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/app_region.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

List<SemanticsNode> serviceNodes(WidgetTester tester) {
  final nodes = <SemanticsNode>[];
  void collect(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.flagsCollection.isButton &&
        StreamingApp.all.any((app) => app.name == data.label)) {
      nodes.add(node);
    }
    node.visitChildren((child) {
      collect(child);
      return true;
    });
  }

  collect(
    tester.binding.renderViews.single.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return nodes;
}

void main() {
  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      app(
        await testPrefs(),
        CreatePartyScreen(
          api: fakeApi({
            'POST /api/parties': {
              'id': 'ABCDEFGH',
              'title': 'Watch party',
              'hostUserId': 'me',
              'appId': 'netflix',
              'chatOn': true,
              'voiceOn': true,
            },
          }),
        ),
      ),
    );
    await tester.pump();
  }

  void expectSelected(WidgetTester tester, String name) {
    expect(
      serviceNodes(tester)
          .where(
            (node) =>
                node.getSemanticsData().flagsCollection.isSelected ==
                Tristate.isTrue,
          )
          .map((node) => node.getSemanticsData().label),
      [name],
    );
  }

  testWidgets('each service has one named action and one selected choice', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await mount(tester);

      for (final service in AppRegion.india.apps) {
        final matches = serviceNodes(tester)
            .where((node) => node.getSemanticsData().label == service.name);
        expect(matches, hasLength(1), reason: service.name);
        final node = matches.single;
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
        expect(
          node.getSemanticsData().hint,
          service.playsInApp ? 'Plays here' : 'Countdown in your own app',
        );
        final childLabels = <String>[];
        node.visitChildren((child) {
          childLabels.add(child.getSemanticsData().label);
          return true;
        });
        expect(
          childLabels,
          isEmpty,
          reason: 'No separate badge or label stops',
        );
      }
      expectSelected(tester, 'YouTube');
      final netflix = serviceNodes(tester)
          .singleWhere((node) => node.getSemanticsData().label == 'Netflix');
      tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
        netflix.id,
        SemanticsAction.tap,
      );
      await tester.pump();
      expectSelected(tester, 'Netflix');
      expect(find.text('What are you watching?'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('Invite preserves an identifiable selected but locked service', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await mount(tester);
      await tester.tap(find.text('Netflix'));
      await tester.pump();
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(find.byType(InviteSheet), findsOneWidget);
      Navigator.of(tester.element(find.byType(InviteSheet))).pop();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Where will you watch?'));
      await tester.pumpAndSettle();
      expectSelected(tester, 'Netflix');
      expect(serviceNodes(tester), hasLength(AppRegion.india.apps.length));
      for (final node in serviceNodes(tester)) {
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
      }
      expect(find.textContaining('Room settings are saved.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  for (final size in [const Size(320, 568), const Size(873, 393)]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('mode and lock cues fit $size at text $scale', (
        tester,
      ) async {
        tester.view.physicalSize = size * 3;
        tester.view.devicePixelRatio = 3;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await mount(tester);
        expect(find.text('Plays here in Yapcorn'), findsOneWidget);
        expect(find.text('Watch in your own app'), findsOneWidget);
        expect(find.textContaining('when the countdown ends.'), findsOneWidget);
        final lockCue = find.textContaining(
          'Invite locks the app, room name, voice and chat.',
        );
        await tester.scrollUntilVisible(
          lockCue,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(tester.element(lockCue), alignment: .5);
        await tester.pumpAndSettle();
        expect(lockCue.hitTestable(), findsOneWidget);
        for (final service in AppRegion.india.apps) {
          final choice = find.text(service.name);
          await tester.ensureVisible(choice);
          await tester.pumpAndSettle();
          expect(choice.hitTestable(), findsOneWidget);
          expect(
            tester.widget<Text>(choice).overflow,
            isNot(TextOverflow.ellipsis),
          );
          expect(tester.takeException(), isNull, reason: service.name);
        }
        // A small phone shows only the icon.
        expect(
          find
              .byWidgetPredicate(
                (w) =>
                    w is Text && w.data == 'Invite' ||
                    w is Tooltip && w.message == 'Invite',
              )
              .hitTestable(),
          findsOneWidget,
        );
        expect(find.text('Launch watch room').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'keyboard lets actions scroll with the form even on a tall phone',
    (tester) async {
      tester.view.physicalSize = phone;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await mount(tester);
      final launch = find.text('Launch watch room');
      final firstChoice = find.text('YouTube');
      expect(launch.hitTestable(), findsOneWidget);

      final link = find.byType(GlassField).first;
      await tester.ensureVisible(link);
      await tester.enterText(link, 'unfinished draft');
      // 544 logical pixels remain, comfortably above both short-layout cutoffs.
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      await tester.ensureVisible(firstChoice);
      await tester.pumpAndSettle();
      expect(firstChoice.hitTestable(), findsOneWidget);
      expect(launch.hitTestable(), findsNothing);
      await tester.ensureVisible(launch);
      await tester.pumpAndSettle();
      expect(launch.hitTestable(), findsOneWidget);
      expect(
        tester.getBottomRight(launch).dy,
        lessThanOrEqualTo(phone.height - 300),
      );
      expect(
        tester.widget<GlassField>(link).controller.text,
        'unfinished draft',
      );

      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      await tester.ensureVisible(firstChoice);
      await tester.pumpAndSettle();
      expect(firstChoice.hitTestable(), findsOneWidget);
      expect(launch.hitTestable(), findsOneWidget);
    },
  );

  testWidgets('each service keeps its own draft through a keyboard change', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(tester);
    final field = find.byType(GlassField).first;
    await tester.ensureVisible(field);
    await tester.enterText(field, 'unfinished draft');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    await tester.ensureVisible(field);
    expect(field.hitTestable(), findsOneWidget);
    expect(
      tester.widget<GlassField>(field).textInputAction,
      TextInputAction.next,
    );
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).last)
          .focusNode
          .hasFocus,
      isTrue,
    );
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    for (final name in ['Netflix', 'YouTube']) {
      await tester.ensureVisible(find.text(name));
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<GlassField>(
              find.byKey(ValueKey('link-${name.toLowerCase()}')),
            )
            .controller
            .text,
        name == 'Netflix' ? '' : 'unfinished draft',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'creation failure is announced and keeps both actions available',
    (tester) async {
      await tester.pumpWidget(
        app(await testPrefs(), CreatePartyScreen(api: fakeApi())),
      );
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      final failure = find.text('Couldn’t open a room. Try again.');
      expect(failure.hitTestable(), findsOneWidget);
      expect(tester.getSemantics(failure).flagsCollection.isLiveRegion, isTrue);
      expect(find.text('Launch watch room').hitTestable(), findsOneWidget);
      expect(find.text('Invite').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'an invite sheet can retry the friend list without sending or exposing the room name',
    (tester) async {
      final routes = <String, Object?>{};
      await tester.pumpWidget(
        app(
          await testPrefs(),
          Scaffold(
            body: InviteSheet(
              code: 'ABCDEFGH',
              title: 'Hidden room title',
              api: fakeApi(routes),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Hidden room title'), findsNothing);
      expect(find.textContaining('Join with code'), findsOneWidget);
      expect(find.text('Share invite'), findsOneWidget);
      expect(find.bySemanticsLabel('Copy room code'), findsOneWidget);
      final retry = find.text('Retry loading friends');
      await tester.ensureVisible(retry);
      routes['GET /api/friends'] = {
        'code': 'AAAAAAA',
        'friends': [
          {'id': 'friend', 'name': 'Test friend'},
        ],
        'incoming': [],
        'outgoing': [],
      };
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.text('Test friend'), findsOneWidget);
      expect(find.text('Invite requested'), findsNothing);
      expect(
        tester
            .widget<GlassPillButton>(
              find.widgetWithText(GlassPillButton, 'Send invite'),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'locked settings and editable media stay reachable at double text size',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await mount(tester);
      for (final cue in [
        find.text('YouTube'),
        find.textContaining('Invite locks'),
      ]) {
        await tester.ensureVisible(cue);
        await tester.pumpAndSettle();
        expect(cue.hitTestable(), findsOneWidget);
      }
      final service = find.text('Netflix');
      await tester.ensureVisible(service);
      await tester.tap(service);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      final close = find.byTooltip('Close');
      await tester.ensureVisible(close);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.byType(InviteSheet), findsNothing);
      final settings = find.byType(SwitchListTile);
      expect(settings, findsNWidgets(2));
      for (final option in tester.widgetList<SwitchListTile>(settings)) {
        expect(option.onChanged, isNull);
      }
      final fields = tester.widgetList<GlassField>(find.byType(GlassField));
      expect(fields.map((field) => field.enabled), [
        true,
        true,
        true,
        true,
        false,
      ]);
      expect(fields.elementAt(3).textInputAction, TextInputAction.done);
      expect(
        find.textContaining('Room settings are saved.').hitTestable(),
        findsOneWidget,
      );
      expect(find.text('Launch watch room').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
