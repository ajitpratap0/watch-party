import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/room_input_assist.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/theme/syncroom.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

const _error = 'Enter a valid YouTube link or video ID, or leave it blank.';

class _Destination extends NavigatorObserver {
  PartyScreen? room;

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute is MaterialPageRoute<void>) {
      room = newRoute.builder(navigator!.context) as PartyScreen;
    }
  }
}

void main() {
  late List<Map<String, dynamic>> creations;
  late _Destination destination;

  Future<void> mount(WidgetTester tester, {Future<void>? response}) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    creations = [];
    final api = ApiClient(
      token: () async => 'token',
      httpClient: MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/api/parties') {
          creations.add(jsonDecode(request.body) as Map<String, dynamic>);
          if (response != null) await response;
          return http.Response(
            jsonEncode({
              'id': 'ABCDEFGH',
              'title': 'Movie night',
              'hostUserId': 'me',
              ...creations.last,
            }),
            201,
          );
        }
        return http.Response('{}', 404);
      }),
    );
    destination = _Destination();
    await tester.pumpWidget(
      PrefsScope(
        prefs: await testPrefs(),
        child: MaterialApp(
          theme: SyncRoom.dark(),
          navigatorObservers: [destination],
          home: CreatePartyScreen(api: api),
        ),
      ),
    );
  }

  Finder linkField() => find.byWidgetPredicate(
    (widget) => widget is GlassField && widget.hint == 'youtube.com/watch?v=…',
  );

  Future<void> enterLink(WidgetTester tester, String text) async {
    await tester.ensureVisible(linkField());
    await tester.enterText(linkField(), text);
    await tester.pump();
  }

  if (roomInputAssistEnabled) {
    testWidgets(
      'shared video suggests an editable name without starting a room',
      (tester) async {
        await mount(tester);
        const share =
            'Midnight Train - YouTube https://youtu.be/abcdefghijk?si=test';
        await enterLink(tester, share);
        final suggestion = find.textContaining('Use “Midnight Train”');
        expect(suggestion, findsOneWidget);
        expect(find.text('Watch party'), findsOneWidget);
        expect(find.byType(Image), findsNothing);
        await tester.ensureVisible(suggestion);
        await tester.tap(suggestion);
        await tester.pump();
        expect(find.text('Midnight Train'), findsOneWidget);
        expect(find.text('https://youtu.be/abcdefghijk'), findsOneWidget);
        expect(find.byType(Image), findsNothing);
        expect(creations, isEmpty);
        expect(destination.room, isNull);
      },
    );
    testWidgets('typed room name survives a clean link suggestion', (
      tester,
    ) async {
      await mount(tester);
      final name = find.byWidgetPredicate(
        (w) => w is GlassField && w.hint == 'Room name',
      );
      await tester.ensureVisible(name);
      await tester.enterText(name, 'Sunday watch');
      await enterLink(
        tester,
        'Midnight Train - YouTube https://youtu.be/abcdefghijk?si=test',
      );
      final clean = find.text('Use clean link');
      await tester.ensureVisible(clean);
      await tester.tap(clean);
      await tester.pump();
      expect(find.text('Sunday watch'), findsOneWidget);
      expect(creations, isEmpty);
    });
  }
  testWidgets('a valid selection does not promise provider playback', (
    tester,
  ) async {
    await mount(tester);
    await enterLink(tester, 'https://youtu.be/dQw4w9WgXcQ');
    expect(find.text('Selected for this room'), findsOneWidget);
    expect(find.text('Ready to sync • plays for everyone'), findsNothing);
    expect(creations, isEmpty);
    expect(destination.room, isNull);
    expect(tester.takeException(), isNull);
  });

  for (final supported in ['', 'dQw4w9WgXcQ', 'https://youtu.be/dQw4w9WgXcQ']) {
    testWidgets('Launch preserves optional or supported input "$supported"', (
      tester,
    ) async {
      await mount(tester);
      await enterLink(tester, supported);
      await tester.runAsync(() async {
        tester.widget<PrimaryPill>(find.byType(PrimaryPill)).onPressed!();
        await Future<void>.delayed(Duration.zero);
      });
      expect(creations, hasLength(1));
      expect(destination.room, isNotNull);
      expect(
        destination.room!.initialVideoId,
        supported.isEmpty ? null : 'dQw4w9WgXcQ',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Launch uses the validated link across a slow response', (
    tester,
  ) async {
    final confirmation = Completer<void>();
    await mount(tester, response: confirmation.future);
    await enterLink(tester, 'https://youtu.be/dQw4w9WgXcQ');
    await tester.tap(find.text('Launch watch room'));
    await tester.pump();
    expect(creations, hasLength(1));
    // Model a late text update queued by the keyboard at submit time.
    tester.widget<GlassField>(linkField()).controller.text =
        'https://youtu.be/short';
    confirmation.complete();
    await tester.idle();
    expect(destination.room?.initialVideoId, 'dQw4w9WgXcQ');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final action in ['Launch watch room', 'Invite']) {
    for (final invalid in ['https://youtu.be/short', 'not a video']) {
      testWidgets('$action rejects "$invalid" without creating a room', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          await mount(tester);
          await enterLink(tester, invalid);
          await tester.tap(find.text(action));
          await tester.pump();
          // Assert before another frame could mount a native room renderer.
          expect(creations, isEmpty);
          expect(find.text(_error).hitTestable(), findsOneWidget);
          expect(
            tester.getSemantics(find.text(_error)).flagsCollection.isLiveRegion,
            isTrue,
          );
          expect(
            tester.widget<GlassField>(linkField()).controller.text,
            invalid,
          );
          expect(find.byType(InviteSheet), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      });
    }
  }

  for (final correction in ['', 'dQw4w9WgXcQ']) {
    testWidgets('correcting invalid input to "$correction" clears its error', (
      tester,
    ) async {
      await mount(tester);
      await enterLink(tester, 'https://youtu.be/short');
      await tester.tap(find.text('Invite'));
      await tester.pump();
      expect(creations, isEmpty);
      expect(find.text(_error), findsOneWidget);
      await enterLink(tester, correction);
      expect(find.text(_error), findsNothing);
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(creations, hasLength(1));
      expect(find.byType(InviteSheet), findsOneWidget);
    });
  }

  for (final action in ['Launch watch room', 'Invite']) {
    testWidgets('$action validates links even after an earlier Invite', (
      tester,
    ) async {
      await mount(tester);
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(InviteSheet))).pop();
      await tester.pumpAndSettle();
      await enterLink(tester, 'https://youtu.be/short');
      await tester.tap(find.text(action));
      await tester.pump();
      expect(creations, hasLength(1));
      expect(destination.room, isNull);
      expect(find.byType(InviteSheet), findsNothing);
      expect(find.text(_error).hitTestable(), findsOneWidget);
      expect(
        tester.widget<GlassField>(linkField()).controller.text,
        'https://youtu.be/short',
      );
    });
  }

  for (final supported in [
    '   ',
    'dQw4w9WgXcQ',
    'https://youtu.be/dQw4w9WgXcQ',
    'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=12',
    'https://www.youtube.com/shorts/dQw4w9WgXcQ',
    'https://www.youtube.com/embed/dQw4w9WgXcQ',
  ]) {
    testWidgets('Invite permits optional or supported input "$supported"', (
      tester,
    ) async {
      await mount(tester);
      await enterLink(tester, supported);
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(creations, hasLength(1));
      expect(find.byType(InviteSheet), findsOneWidget);
      expect(find.text(_error), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'changing service clears the YouTube error and permits companion Invite',
    (tester) async {
      await mount(tester);
      await enterLink(tester, 'https://youtu.be/short');
      await tester.tap(find.text('Invite'));
      await tester.pump();
      expect(creations, isEmpty);
      expect(find.text(_error), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Netflix'),
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Netflix'));
      await tester.pump();
      expect(find.text(_error), findsNothing);
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(creations.single['appId'], 'netflix');
      expect(find.byType(InviteSheet), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
