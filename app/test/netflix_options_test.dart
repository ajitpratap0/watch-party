import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/netflix_options.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

void main() {
  const title = 'Dark & Light? #2 + café';
  const label = '$title · S2 E3';
  final store = Uri.parse('https://apps.apple.com/app/id363590051');
  late FakeSession session;
  late AppPrefs prefs;
  late List<String> copied;
  late List<Uri> opened;

  void load(String label) {
    const me = Member(id: 'guest', name: 'Guest');
    session.show(
      me: me,
      members: const [me],
      host: 'other',
      state: PlaybackState(
        mediaId: 'nf:80100172',
        mediaTitle: label,
        playing: false,
        refTime: 0,
        position: 754,
        rate: 1,
        version: session.state.version + 1,
      ),
    );
  }

  Future<void> mount(
    WidgetTester tester, {
    Future<bool> Function(Uri)? launch,
    bool hasStore = true,
  }) async {
    prefs = await testPrefs();
    await prefs.bindAccount('a');
    session = FakeSession();
    addTearDown(session.dispose);
    load(label);
    copied = [];
    opened = [];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      },
    );
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () => showNetflixOptions(
                  context,
                  session,
                  openUrl: (uri) async {
                    opened.add(uri);
                    return launch == null ? true : await launch(uri);
                  },
                  store: hasStore ? store : null,
                ),
                child: const Text('Options'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Options'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'linked titles can still be searched with a single encoded query',
    (tester) async {
      await mount(tester);
      expect(find.text(label), findsOneWidget);
      expect(find.textContaining('profile'), findsOneWidget);
      expect(find.textContaining('episode'), findsOneWidget);
      expect(opened, isEmpty);
      await tester.tap(find.text('Search by title'));
      await tester.pumpAndSettle();
      expect(
        opened.single,
        Uri.https('www.netflix.com', '/search', {'q': title}),
      );
      expect(copied, isEmpty);
    },
  );

  testWidgets('copy writes only the title and a missing store is hidden', (
    tester,
  ) async {
    await mount(tester, hasStore: false);
    expect(find.textContaining('App Store'), findsNothing);
    await tester.tap(find.text('Copy title'));
    await tester.pumpAndSettle();
    expect(copied, [title]);
    expect(find.text('Title copied'), findsOneWidget);
    expect(opened, isEmpty);
  });

  testWidgets(
    'failed searches and store errors leave manual recovery available',
    (tester) async {
      await mount(
        tester,
        launch: (uri) async {
          if (uri == store) throw Exception('private details');
          return false;
        },
      );
      await tester.tap(find.text('Search by title'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Couldn’t open'), findsOneWidget);
      expect(opened, hasLength(1));
      await tester.tap(find.textContaining('App Store'));
      await tester.pumpAndSettle();
      expect(opened.last, store);
      expect(find.textContaining('private details'), findsNothing);
      expect(find.text('Copy title'), findsOneWidget);
    },
  );

  testWidgets('old episode callbacks cannot copy a stale title', (
    tester,
  ) async {
    await mount(tester);
    load('Next episode');
    await tester.tap(find.text('Copy title'));
    await tester.pumpAndSettle();
    expect(copied, isEmpty);
    expect(find.text(label), findsNothing);
  });

  testWidgets('account changes block actions before the sheet rebuilds', (
    tester,
  ) async {
    await mount(tester);
    await prefs.bindAccount('b');
    await tester.tap(find.text('Search by title'));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    expect(find.text(label), findsNothing);
  });

  testWidgets(
    'ignore duplicate taps and late failures after an episode change',
    (tester) async {
      final pending = Completer<bool>();
      await mount(tester, launch: (_) => pending.future);
      await tester.tap(find.text('Search by title'));
      await tester.tap(find.text('Search by title'));
      load('Next episode');
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(opened, hasLength(1));
      expect(find.textContaining('Couldn’t open'), findsNothing);
      expect(find.text('Search by title'), findsNothing);
    },
  );

  testWidgets('clipboard failure stays private and allows another action', (
    tester,
  ) async {
    await mount(tester);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          throw PlatformException(code: 'failed', message: 'private details');
        }
        return null;
      },
    );
    await tester.tap(find.text('Copy title'));
    await tester.pumpAndSettle();
    expect(find.text('Couldn’t copy the title.'), findsOneWidget);
    expect(find.textContaining('private details'), findsNothing);
    await tester.tap(find.text('Open App Store'));
    await tester.pumpAndSettle();
    expect(opened, [store]);
    expect(find.text(label), findsNothing);
  });

  testWidgets('a disconnected session cannot open the store', (tester) async {
    await mount(tester);
    session.status = ConnectionStatus.reconnecting;
    await tester.tap(find.text('Open App Store'));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
  });

  testWidgets('a small phone can scroll to Close at double text size', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(tester);
    expect(find.text(label), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text(label), findsNothing);
    expect(opened, isEmpty);
    expect(copied, isEmpty);
  });
}
