import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/push/push_service.dart';

import 'support/harness.dart';

const inviteText = 'You’re invited to a watch party\nOpen SyncRoom to join.';
const startedText = 'A watch party has started\nOpen SyncRoom to join.';

void main() {
  for (final type in ['invite', 'party_started', null]) {
    testWidgets('legacy ${type ?? 'untyped'} alerts show generic text', (
      tester,
    ) async {
      final messages = StreamController<PushPayload>.broadcast();
      final links = InviteLinks(const Stream<Uri>.empty());
      addTearDown(() async {
        await messages.close();
        links.dispose();
      });
      await tester.pumpWidget(
        app(
          await testPrefs(),
          PushBanner(
            messages: messages.stream,
            links: links,
            child: const Scaffold(body: Text('Home')),
          ),
        ),
      );
      messages.add(
        PushPayload(
          type: type,
          partyId: 'ABCDEFGH',
          title: 'Alice invited you to watch Private movie ABCDEFGH',
          body: 'Bob started Secret room https://example.com/j/ABCDEFGH',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(type == 'party_started' ? startedText : inviteText),
        findsOneWidget,
      );
      for (final privateText in [
        'Alice',
        'Bob',
        'Private movie',
        'Secret room',
        'ABCDEFGH',
        'https://example.com',
      ]) {
        expect(find.textContaining(privateText), findsNothing);
      }
      await tester.tap(find.text('Join'));
      expect(links.take(), 'ABCDEFGH');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('screen reader users keep Join available after eight seconds', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final messages = StreamController<PushPayload>.broadcast();
    final links = InviteLinks(const Stream<Uri>.empty());
    addTearDown(() async {
      await messages.close();
      links.dispose();
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        PushBanner(
          messages: messages.stream,
          links: links,
          child: const Scaffold(body: Text('Home')),
        ),
      ),
    );
    messages.add(
      const PushPayload(partyId: 'ABCDEFGH', title: 'Accessible invite'),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text(inviteText), findsOneWidget);
    await tester.tap(find.text('Join'));
    expect(links.take(), 'ABCDEFGH');
    expect(tester.takeException(), isNull);
  });

  testWidgets('generic invitations keep Join accessible with large text', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final messages = StreamController<PushPayload>.broadcast();
    final links = InviteLinks(const Stream<Uri>.empty());
    addTearDown(() async {
      await messages.close();
      links.dispose();
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        PushBanner(
          messages: messages.stream,
          links: links,
          child: const Scaffold(body: Text('Home')),
        ),
      ),
    );
    const title = 'Your friends invited you to a Friday movie night together';
    messages.add(const PushPayload(partyId: 'ABCDEFGH', title: title));
    await tester.pumpAndSettle();
    expect(find.text(inviteText), findsOneWidget);
    expect(find.text(title), findsNothing);
    final join = find.bySemanticsLabel('Join');
    expect(join, findsOneWidget);
    final data = tester.getSemantics(join).getSemanticsData();
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(data.flagsCollection.isButton, isTrue);
    final button = find.widgetWithText(TextButton, 'Join');
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    await tester.tap(button);
    expect(links.take(), 'ABCDEFGH');
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  for (final queued in [false, true]) {
    testWidgets(
      'account replacement removes ${queued ? 'queued' : 'visible'} old invites with the messenger intact',
      (tester) async {
        final messages = StreamController<PushPayload>.broadcast();
        final replacement = StreamController<PushPayload>.broadcast();
        final links = InviteLinks(const Stream<Uri>.empty());
        final newLinks = InviteLinks(const Stream<Uri>.empty());
        addTearDown(() async {
          await messages.close();
          await replacement.close();
          links.dispose();
          newLinks.dispose();
        });
        final prefs = await testPrefs();
        Widget shell(bool second) => app(
          prefs,
          PushBanner(
            key: ValueKey(second),
            messages: second ? replacement.stream : messages.stream,
            links: second ? newLinks : links,
            child: const Scaffold(body: Text('Home')),
          ),
        );
        await tester.pumpWidget(shell(false));
        final messenger = ScaffoldMessenger.of(
          tester.element(find.text('Home')),
        );
        if (queued) {
          messenger.showSnackBar(
            const SnackBar(content: Text('Settings saved')),
          );
          await tester.pumpAndSettle();
        }
        messages.add(
          const PushPayload(partyId: 'ABCDEFGH', title: 'Private old invite'),
        );
        await tester.pumpAndSettle();
        await tester.pumpWidget(shell(true));
        expect(find.text(inviteText), findsNothing);
        expect(find.text('Private old invite'), findsNothing);
        expect(find.text('Join'), findsNothing);
        expect(
          ScaffoldMessenger.of(tester.element(find.text('Home'))),
          same(messenger),
        );
        await tester.pumpAndSettle();
        expect(find.text(inviteText), findsNothing);
        expect(find.text('Private old invite'), findsNothing);
        expect(find.text('Join'), findsNothing);
        if (queued) {
          expect(find.text('Settings saved'), findsOneWidget);
          messenger.hideCurrentSnackBar();
          // The queued item must reveal neither the previous invite nor Join,
          // including its first frame on the new account's scaffold.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.text(inviteText), findsNothing);
          expect(find.text('Private old invite'), findsNothing);
          expect(find.text('Join'), findsNothing);
        }
        replacement.add(
          const PushPayload(partyId: 'ZZZZZZZZ', title: 'New account invite'),
        );
        await tester.pumpAndSettle();
        expect(find.text(inviteText), findsOneWidget);
        await tester.tap(find.text('Join'));
        expect(newLinks.take(), 'ZZZZZZZZ');
        expect(links.take(), isNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('an ignored invitation expires after eight seconds', (
    tester,
  ) async {
    final messages = StreamController<PushPayload>.broadcast();
    final links = InviteLinks(const Stream<Uri>.empty());
    addTearDown(() async {
      await messages.close();
      links.dispose();
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        PushBanner(
          messages: messages.stream,
          links: links,
          child: const Scaffold(body: Text('Home')),
        ),
      ),
    );
    messages.add(
      const PushPayload(partyId: 'ABCDEFGH', title: 'Ignored invite'),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 7));
    expect(find.text(inviteText), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text(inviteText), findsNothing);
    expect(find.text('Join'), findsNothing);
    expect(links.take(), isNull);
    expect(tester.takeException(), isNull);
  });

  for (final change in ['dispose', 'stream', 'links']) {
    testWidgets('a stale Join action cannot survive $change', (tester) async {
      final messages = StreamController<PushPayload>.broadcast();
      final replacement = StreamController<PushPayload>.broadcast();
      final links = InviteLinks(const Stream<Uri>.empty());
      final newLinks = InviteLinks(const Stream<Uri>.empty());
      addTearDown(() async {
        await messages.close();
        await replacement.close();
        links.dispose();
        newLinks.dispose();
      });
      final prefs = await testPrefs();
      Widget shell(Stream<PushPayload> stream, InviteLinks invites) => app(
        prefs,
        PushBanner(
          messages: stream,
          links: invites,
          child: const Scaffold(body: Text('Home')),
        ),
      );
      await tester.pumpWidget(shell(messages.stream, links));
      messages.add(
        const PushPayload(partyId: 'ABCDEFGH', title: 'First invite'),
      );
      await tester.pumpAndSettle();
      final staleJoin = tester
          .widget<SnackBarAction>(find.byType(SnackBarAction))
          .onPressed;
      messages.add(
        const PushPayload(partyId: 'K7Q2MXAB', title: 'Middle invite'),
      );
      await tester.pump();
      // Even before dismissal finishes, the older action must be inert.
      staleJoin();
      expect(links.take(), isNull);
      await tester.pumpWidget(
        change == 'dispose'
            ? const SizedBox.shrink()
            : shell(
                change == 'stream' ? replacement.stream : messages.stream,
                change == 'links' ? newLinks : links,
              ),
      );
      staleJoin();
      await tester.pumpAndSettle();
      expect(links.take(), isNull);
      expect(newLinks.take(), isNull);
      expect(find.text(inviteText), findsNothing);
      expect(find.text('Middle invite'), findsNothing);
      if (change != 'dispose') {
        messages.add(
          const PushPayload(partyId: 'ZZZZZZZZ', title: 'Old source'),
        );
        if (change == 'stream') {
          await tester.pumpAndSettle();
          expect(find.text(inviteText), findsNothing);
          expect(find.text('Old source'), findsNothing);
        }
        final source = change == 'stream' ? replacement : messages;
        source.add(
          const PushPayload(partyId: 'ZZZZZZZZ', title: 'Latest invite'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Join'));
        expect((change == 'links' ? newLinks : links).take(), 'ZZZZZZZZ');
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('invites waiting behind another message do not dismiss it', (
    tester,
  ) async {
    final messages = StreamController<PushPayload>.broadcast();
    final links = InviteLinks(const Stream<Uri>.empty());
    addTearDown(() async {
      await messages.close();
      links.dispose();
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        PushBanner(
          messages: messages.stream,
          links: links,
          child: const Scaffold(body: Text('Home')),
        ),
      ),
    );
    final messenger = ScaffoldMessenger.of(tester.element(find.text('Home')));
    messenger.showSnackBar(const SnackBar(content: Text('Settings saved')));
    await tester.pumpAndSettle();
    for (final code in ['ABCDEFGH', 'K7Q2MXAB', 'ZZZZZZZZ']) {
      messages.add(PushPayload(partyId: code, title: code));
      await tester.pumpAndSettle();
      expect(find.text('Settings saved'), findsOneWidget);
    }
    messenger.hideCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.text(inviteText), findsOneWidget);
    expect(find.text('ZZZZZZZZ'), findsNothing);
    await tester.tap(find.text('Join'));
    expect(links.take(), 'ZZZZZZZZ');
    expect(tester.takeException(), isNull);
  });

  testWidgets('replacing invites preserves an unrelated queued message', (
    tester,
  ) async {
    final messages = StreamController<PushPayload>.broadcast();
    final links = InviteLinks(const Stream<Uri>.empty());
    addTearDown(() async {
      await messages.close();
      links.dispose();
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        PushBanner(
          messages: messages.stream,
          links: links,
          child: const Scaffold(body: Text('Home')),
        ),
      ),
    );
    messages.add(const PushPayload(partyId: 'ABCDEFGH', title: 'First invite'));
    await tester.pumpAndSettle();
    final messenger = ScaffoldMessenger.of(tester.element(find.text('Home')));
    messenger.showSnackBar(const SnackBar(content: Text('Settings saved')));
    messages.add(
      const PushPayload(partyId: 'K7Q2MXAB', title: 'Middle invite'),
    );
    messages.add(
      const PushPayload(partyId: 'ZZZZZZZZ', title: 'Latest invite'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Settings saved'), findsOneWidget);
    messenger.hideCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.text(inviteText), findsOneWidget);
    expect(find.text('Middle invite'), findsNothing);
    await tester.tap(find.text('Join'));
    expect(links.take(), 'ZZZZZZZZ');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a foreground invite burst offers only the latest room', (
    tester,
  ) async {
    final messages = StreamController<PushPayload>.broadcast();
    final links = InviteLinks(const Stream<Uri>.empty());
    addTearDown(() async {
      await messages.close();
      links.dispose();
    });
    final api = fakeApi({
      for (final code in ['ABCDEFGH', 'K7Q2MXAB', 'ZZZZZZZZ'])
        'GET /api/parties/$code': {
          'id': code,
          'title': code,
          'hostUserId': 'host',
        },
      'GET /api/voice': {'enabled': false},
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        InviteLinkJoiner(
          links: links,
          api: api,
          child: PushBanner(
            messages: messages.stream,
            links: links,
            child: const Scaffold(body: Text('Home')),
          ),
        ),
      ),
    );
    messages.add(const PushPayload(partyId: 'ABCDEFGH', title: 'First invite'));
    await tester.pumpAndSettle();
    messages.add(
      const PushPayload(partyId: 'K7Q2MXAB', title: 'Middle invite'),
    );
    messages.add(
      const PushPayload(partyId: 'ZZZZZZZZ', title: 'Latest invite'),
    );
    await tester.pumpAndSettle();

    expect(find.text(inviteText), findsOneWidget);
    expect(find.text('Middle invite'), findsNothing);
    await tester.tap(find.text('Join'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
      'ZZZZZZZZ',
    );
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text('Middle invite'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
