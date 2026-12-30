import 'dart:async';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/companion.dart';
import 'package:watch_party/party/companion_room.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

class _GuestSession extends FakeSession {
  _GuestSession() {
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
  }

  bool current = true;
  @override
  bool Function() get isCurrent =>
      () => current;

  int now = 10000;

  @override
  int serverNow() => now;

  void loadTitle(String mediaId, {String title = 'Dark', int? start}) {
    const me = Member(id: 'guest', name: 'Guest');
    const other = Member(id: 'host', name: 'Host');
    show(
      me: me,
      members: const [me, other],
      host: other.id,
      state: PlaybackState(
        mediaId: mediaId,
        mediaTitle: title,
        playing: start != null,
        refTime: start ?? now,
        position: 754,
        rate: 1,
        version: state.version + 1,
      ),
    );
  }
}

void main() {
  Future<_GuestSession> mount(WidgetTester tester, UrlOpener open) async {
    final session = _GuestSession()..loadTitle('nf:80100172');
    addTearDown(session.dispose);
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: ListenableBuilder(
            listenable: session,
            builder: (_, _) => CompanionPanel(session: session, openUrl: open),
          ),
        ),
      ),
    );
    return session;
  }

  testWidgets('a stale account cannot launch a title or a fallback store', (
    tester,
  ) async {
    final opened = <Uri>[];
    final result = Completer<bool>();
    final session = await mount(tester, (uri) {
      opened.add(uri);
      return result.future;
    });
    session.current = false;
    await tester.tap(find.text('Open Netflix'));
    expect(opened, isEmpty);
    session.current = true;
    await tester.tap(find.text('Open Netflix'));
    session.current = false;
    result.complete(false);
    await tester.pump();
    expect(opened.single.host, 'www.netflix.com');
    expect(find.byType(SnackBar), findsNothing);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('a failed title link opens the correct store on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final opened = <Uri>[];
        await mount(tester, (url) async {
          opened.add(url);
          return opened.length == 2;
        });
        await tester.tap(find.text('Open Netflix'));
        await tester.pump();
        expect(opened.map((uri) => uri.toString()), [
          'https://www.netflix.com/title/80100172',
          if (platform == TargetPlatform.iOS)
            'https://apps.apple.com/app/id363590051'
          else
            'https://play.google.com/store/apps/details?id=com.netflix.mediaclient',
        ]);
        expect(find.byType(SnackBar), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('each companion has a matching iPhone store destination', (
    tester,
  ) async {
    const expected = {
      'netflix': '363590051',
      'prime': '545519333',
      'jiohotstar': '934459219',
      'appletv': '1174078549',
      'zee5': '743691886',
      'sonyliv': '587794258',
      'disneyplus': '1446075923',
      'hbomax': '1666653815',
      'willow': '370916083',
      'skygo': '446086440',
      'now': '512266300',
      'kayo': '1434518367',
      'shahid': '879915134',
      'starzplay': '962284784',
      'osnplus': '862390640',
      'cricbuzz': '360466413',
    };
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final opened = <Uri>[];
      final session = await mount(tester, (url) async {
        opened.add(url);
        return url.host == 'apps.apple.com';
      });
      for (final service in CompanionApp.all) {
        opened.clear();
        session.loadTitle('${service.prefix}:q-abc');
        await tester.pump();
        await tester.tap(find.text('Open ${service.name}'));
        await tester.pump();
        expect(opened, hasLength(2), reason: service.name);
        expect(
          opened.last.toString(),
          'https://apps.apple.com/app/id${expected[service.appId]}',
        );
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a failed store launch reports an error in the same room', (
    tester,
  ) async {
    await mount(tester, (_) async => false);
    await tester.tap(find.text('Open Netflix'));
    await tester.pump();
    expect(find.text('Couldn’t open Netflix on this device'), findsOneWidget);
  });

  testWidgets('successful title search skips the store', (tester) async {
    final opened = <Uri>[];
    final session = await mount(tester, (url) async {
      opened.add(url);
      return true;
    });
    session.loadTitle('pv:q-abc', title: 'Worlds & Wonders');
    await tester.pump();
    await tester.tap(find.text('Open Prime Video'));
    await tester.pump();
    expect(opened.single.host, 'www.primevideo.com');
    expect(opened.single.queryParameters['phrase'], 'Worlds & Wonders');
  });

  for (final leave in [true, false]) {
    testWidgets(
      'a late failure does not open a store after ${leave ? "leaving" : "changing titles"}',
      (tester) async {
        final result = Completer<bool>();
        final opened = <Uri>[];
        final session = await mount(tester, (url) {
          opened.add(url);
          return result.future;
        });
        await tester.tap(find.text('Open Netflix'));
        if (leave) {
          await tester.pumpWidget(const SizedBox.shrink());
        } else {
          session.loadTitle('pv:q-abc', title: 'Another show');
          await tester.pump();
        }
        result.complete(false);
        await tester.pump();
        expect(opened, hasLength(1));
        expect(tester.takeException(), isNull);
        expect(find.byType(SnackBar), findsNothing);
      },
    );
  }

  testWidgets('guests see when to press play in their own app', (tester) async {
    final session = await mount(tester, (_) async => true);
    expect(find.textContaining('Pause Netflix at 12:34'), findsOneWidget);
    session.loadTitle('nf:80100172', start: session.now + 2500);
    await tester.pump();
    expect(find.text('3'), findsOneWidget);
    expect(
      find.text('Press play in Netflix when the countdown ends.'),
      findsOneWidget,
    );
    session.now += 2500;
    await tester.pump(const Duration(milliseconds: 2500));
    expect(find.text('Play!'), findsOneWidget);
    expect(find.text('Press play in Netflix now.'), findsOneWidget);
    session.now += 2000;
    await tester.pump(const Duration(milliseconds: 2000));
    expect(find.text('Playing'), findsOneWidget);
    expect(find.text('Press play in Netflix now.'), findsNothing);
  });
}
