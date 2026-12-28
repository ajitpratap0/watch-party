import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/local_job.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';

import 'support/harness.dart';

void main() {
  late FakeSession session;
  late TextEditingController chat;
  late TextEditingController video;
  late ValueNotifier<SyncHealth> health;
  late List<String> chats;
  late List<String> videos;
  setUp(() {
    session = FakeSession();
    session.voice = CloudflareVoice(
      api: fakeApi(),
      code: 'ROOM',
      announce: (_) {},
    );
    addTearDown(session.voice!.dispose);
    chat = TextEditingController();
    video = TextEditingController();
    health = ValueNotifier(SyncHealth.ok);
    chats = [];
    videos = [];
  });
  tearDown(() {
    session.dispose();
    chat.dispose();
    video.dispose();
    health.dispose();
  });
  void show(ConnectionStatus status, {bool host = false}) {
    const me = Member(id: 'me', name: 'Me');
    session.show(
      me: me,
      members: const [me],
      host: host ? 'me' : 'other',
      status: status,
    );
  }

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        RoomView(
          title: 'Movie night',
          app: StreamingApp.youtube,
          session: session,
          player: const SizedBox.shrink(),
          health: health,
          voice: null,
          events: const [],
          chatInput: chat,
          videoInput: video,
          onSend: () {
            chats.add(chat.text);
            chat.clear();
          },
          onLoadVideo: () {
            videos.add(video.text);
            video.clear();
          },
          onResync: () {},
          onStats: () {},
          onInvite: () {},
          onPassRemote: () {},
        ),
      ),
    );
  }

  final chatField = find.byWidgetPredicate(
    (w) =>
        w is TextField &&
        w.decoration?.hintText == 'Say something to the crew…',
  );

  const channel = MethodChannel('syncroom/dictation');
  const enabled = bool.fromEnvironment('WP_DICTATION');
  final dictate = find.byTooltip('Dictate draft');
  final cancel = find.byTooltip('Cancel dictation');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  Future<void> prepare(
    WidgetTester tester,
    Future<Object?> Function(MethodCall) handler,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    messenger.setMockMethodCallHandler(channel, handler);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    show(ConnectionStatus.connected);
    await mount(tester);
  }

  if (!enabled) {
    testWidgets('dictation stays off unless explicitly enabled', (
      tester,
    ) async {
      await prepare(tester, (_) => fail('unexpected native request'));
      expect(dictate, findsNothing);
    });
  } else {
    testWidgets('a busy job or denied speech leaves keyboard Send working', (
      tester,
    ) async {
      var calls = 0;
      await prepare(tester, (call) async {
        calls++;
        return null;
      });
      final owner = Object();
      expect(LocalJob.tryAcquire(owner), isTrue);
      await tester.tap(dictate);
      await tester.pump();
      LocalJob.release(owner);
      expect(calls, 0);
      await tester.enterText(chatField, 'typed');
      await tester.tap(dictate);
      await tester.pump();
      expect(calls, 1);
      expect(chat.text, 'typed');
      expect(cancel, findsNothing);
      session.voice!.reserveDictation(() async => true)!.finish();
      await tester.testTextInput.receiveAction(TextInputAction.send);
      expect(chats, ['typed']);
    });

    testWidgets('retry microphone release after another recording ends', (
      tester,
    ) async {
      final transcript = Completer<String?>();
      var idle = false;
      var starts = 0;
      await prepare(tester, (call) async {
        if (call.method == 'start') {
          starts++;
          if (starts == 1) return await transcript.future;
          return 'safe';
        }
        return idle;
      });
      await tester.tap(dictate);
      await tester.pump();
      expect(starts, 1);
      expect(CloudflareVoice.pendingDictationRelease, isNull);
      expect(cancel, findsOneWidget);
      await tester.tap(cancel);
      await tester.pump();
      transcript.complete('late');
      await tester.pump();
      final retry = find.byTooltip('Retry microphone release');
      expect(retry, findsOneWidget);
      expect(chat.text, isEmpty);
      expect(LocalJob.tryAcquire(Object()), isFalse);
      idle = true;
      await tester.tap(retry);
      await tester.pump();
      expect(starts, 1);
      expect(chat.text, isEmpty);
      await tester.tap(dictate);
      await tester.pump();
      expect(starts, 2);
      expect(chat.text, 'safe');
      expect(chats, isEmpty);
    });

    testWidgets('dictation appends editable text and only Send transmits', (
      tester,
    ) async {
      await prepare(tester, (call) async {
        expect(call.method, 'start');
        expect((call.arguments as Map)['locale'], isNotEmpty);
        return ' world ';
      });
      await tester.enterText(chatField, 'hello');
      await tester.tap(dictate);
      await tester.pump();
      expect(chat.text, 'hello world');
      expect(chats, isEmpty);
      await tester.enterText(chatField, 'edited');
      await tester.tap(find.byTooltip('Send'));
      expect(chats, ['edited']);
    });

    testWidgets(
      'refusal and oversize results preserve input by UTF-16 length',
      (tester) async {
        final replies = <String?>[null, '😀', 'z'];
        await prepare(tester, (_) async => replies.removeAt(0));
        final initial = 'x' * 498;
        await tester.enterText(chatField, initial);
        for (final expected in [initial, initial, '$initial z']) {
          await tester.tap(dictate);
          await tester.pump();
          expect(chat.text, expected);
        }
        expect(chats, isEmpty);
      },
    );

    for (final event in [
      'cancel',
      'edit',
      'reconnect',
      'background',
      'cover',
      'recovery',
    ]) {
      testWidgets('discard delayed speech after $event', (tester) async {
        final pending = Completer<String?>();
        String? id;
        var cancels = 0;
        await prepare(tester, (call) async {
          if (call.method == 'start') {
            id = (call.arguments as Map)['id'];
            return pending.future;
          }
          expect(call.method, 'cancel');
          expect((call.arguments as Map)['id'], id);
          cancels++;
          return true;
        });
        await tester.enterText(chatField, 'before');
        await tester.tap(dictate);
        await tester.pump();
        expect(cancel, findsOneWidget);
        switch (event) {
          case 'cancel':
            await tester.tap(cancel);
          case 'edit':
            chat.text = 'change';
            chat.text = 'before';
          case 'reconnect':
            show(ConnectionStatus.reconnecting);
            show(ConnectionStatus.connected);
          case 'background':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          case 'cover':
            unawaited(
              showDialog<void>(
                context: tester.element(chatField),
                builder: (_) => const AlertDialog(),
              ),
            );
          case 'recovery':
            health.value = const SyncHealth(SyncPhase.syncing);
            health.value = SyncHealth.ok;
        }
        await tester.pump();
        expect(cancels, 1);
        pending.complete('late');
        await tester.pump();
        expect(chat.text, 'before');
        expect(chats, isEmpty);
      });
    }
  }

  for (final keyboard in [false, true]) {
    testWidgets(
      'reconnecting keeps a chat draft on ${keyboard ? 'keyboard' : 'button'} send',
      (tester) async {
        show(ConnectionStatus.reconnecting);
        await mount(tester);
        await tester.enterText(chatField, 'keep this draft');
        if (keyboard) {
          await tester.testTextInput.receiveAction(TextInputAction.send);
        } else {
          await tester.tap(find.byTooltip('Send'));
        }
        await tester.pump();
        expect(chat.text, 'keep this draft');
        expect(chats, isEmpty);
        expect(find.textContaining('Reconnecting'), findsOneWidget);
        show(ConnectionStatus.connected);
        await tester.pump();
        await tester.tap(find.byTooltip('Send'));
        expect(chats, ['keep this draft']);
        expect(chat.text, isEmpty);
      },
    );
  }

  testWidgets('chat length is validated without losing the draft', (
    tester,
  ) async {
    show(ConnectionStatus.connected);
    await mount(tester);
    await tester.enterText(chatField, 'x' * 501);
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(chat.text.length, 501);
    expect(chats, isEmpty);
    expect(find.textContaining('500 characters'), findsOneWidget);
    await tester.enterText(chatField, 'x' * 500);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    expect(chats.single.length, 500);
    expect(chat.text, isEmpty);
    await tester.enterText(chatField, '   ');
    await tester.tap(find.byTooltip('Send'));
    expect(chats, hasLength(1));
    expect(chat.text, '   ');
  });

  for (final keyboard in [false, true]) {
    testWidgets(
      'reconnecting keeps a host link on ${keyboard ? 'keyboard' : 'button'} submit',
      (tester) async {
        show(ConnectionStatus.reconnecting, host: true);
        await mount(tester);
        final field = find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.decoration?.hintText == 'Paste a YouTube link',
        );
        await tester.enterText(field, 'dQw4w9WgXcQ');
        if (keyboard) {
          await tester.testTextInput.receiveAction(TextInputAction.done);
        } else {
          await tester.tap(find.byTooltip('Play for everyone'));
        }
        await tester.pump();
        expect(video.text, 'dQw4w9WgXcQ');
        expect(videos, isEmpty);
        show(ConnectionStatus.connected, host: true);
        await tester.pump();
        await tester.tap(find.byTooltip('Play for everyone'));
        expect(videos, ['dQw4w9WgXcQ']);
        expect(video.text, isEmpty);
      },
    );
  }
}
