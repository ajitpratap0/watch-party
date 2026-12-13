import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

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
          chatOn: true,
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
