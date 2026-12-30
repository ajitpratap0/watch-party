import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/background_chat.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

class _Session extends FakeSession {
  final sent = <String>[];
  @override
  void sendChat(String text) => sent.add(text);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const me = Member(id: 'me', name: 'Ajit');
  const priya = Member(id: 'priya', name: 'Priya');
  late List<MethodCall> calls;
  late _Session session;
  late BackgroundChat chat;

  ChatMessage message(String id, Member from, String text) =>
      ChatMessage(id: id, from: from, text: text, at: 1000);
  Map<Object?, Object?> last() => calls.last.arguments as Map;
  Iterable<Object?> ids() => calls
      .where((c) => c.method == 'message')
      .map((c) => (c.arguments as Map)['id']);

  void lifecycle(List<AppLifecycleState> states) =>
      states.forEach(binding.handleAppLifecycleStateChanged);
  void leaveApp() => lifecycle([
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]);
  void returnToApp() => lifecycle([
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]);

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      BackgroundChat.channel,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    session = _Session()..show(members: [me, priya], me: me, host: me.id);
    chat = BackgroundChat(session);
  });

  tearDown(() {
    chat.dispose();
    session.dispose();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      BackgroundChat.channel,
      null,
    );
    debugDefaultTargetPlatformOverride = null;
  });

  /// Sends a native reply and collects its answer.
  List<Object?> reply(String text) {
    final answers = <Object?>[];
    binding.defaultBinaryMessenger.handlePlatformMessage(
      BackgroundChat.channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('reply', text)),
      (data) => answers.add(const StandardMethodCodec().decodeEnvelope(data!)),
    );
    return answers;
  }

  test('only messages received in another app notify', () {
    expect(calls.single.method, 'open');
    session.roomChat.add(message('1', priya, 'hi'));
    expect(last()['notify'], isFalse);
    leaveApp();
    session.roomChat.add(message('2', priya, 'that twist!'));
    expect(last(), {
      'id': '2',
      'name': 'Priya',
      'text': 'that twist!',
      'at': 1000,
      'mine': false,
      'notify': true,
    });
    expect(ids(), ['1', '2'], reason: 'each message goes over once');
    returnToApp();
    expect(calls.last.method, 'hide');
  });

  test('a reply succeeds when the room echoes it', () {
    fakeAsync((async) {
      leaveApp();
      final answers = reply(' same here ');
      async.flushMicrotasks();
      expect(session.sent, ['same here']);
      expect(answers, isEmpty);
      session.roomChat.add(message('1', priya, 'same here'));
      async.flushMicrotasks();
      expect(answers, isEmpty, reason: 'a friend wrote the same words');
      session.roomChat.add(message('2', me, 'same here'));
      async.flushMicrotasks();
      expect(last()['mine'], isTrue);
      expect(answers, ['sent']);
    });
  });

  test('a slow reply is unconfirmed, and a retry does not send it twice', () {
    fakeAsync((async) {
      final first = reply('hello?');
      async.elapse(BackgroundChat.echoTimeout);
      expect(first, ['unconfirmed']);
      final retry = reply('hello?');
      async.flushMicrotasks();
      expect(session.sent, ['hello?']);
      session.roomChat.add(message('1', me, 'hello?'));
      async.flushMicrotasks();
      expect(retry, ['sent']);
      reply('hello?');
      async.flushMicrotasks();
      expect(session.sent.length, 2, reason: 'a later repeat is deliberate');
      async.elapse(BackgroundChat.echoTimeout);
    });
  });

  test('a retry after a lost connection sends again', () {
    fakeAsync((async) {
      final first = reply('hello?');
      void connection(ConnectionStatus status) => session.show(
        members: [me, priya],
        me: me,
        host: me.id,
        status: status,
      );
      connection(ConnectionStatus.reconnecting);
      async.flushMicrotasks();
      expect(first, ['unconfirmed']);
      connection(ConnectionStatus.connected);
      reply('hello?');
      async.flushMicrotasks();
      expect(session.sent.length, 2);
      async.elapse(BackgroundChat.echoTimeout);
    });
  });

  test('a reply is refused offline, empty or too long', () {
    fakeAsync((async) {
      final empty = reply('  ');
      final long = reply('x' * (maxChatLength + 1));
      async.flushMicrotasks();
      session.show(
        members: [me],
        me: me,
        host: me.id,
        status: ConnectionStatus.reconnecting,
      );
      final offline = reply('hello');
      async.flushMicrotasks();
      expect(empty, ['refused']);
      expect(long, ['refused']);
      expect(offline, ['refused']);
      expect(session.sent, isEmpty);
    });
  });

  test(
    'blocking someone clears their messages without announcing the rest',
    () {
      leaveApp();
      session.roomChat.add(message('1', me, 'hi'));
      session.roomChat.add(message('2', priya, 'rude'));
      calls.clear();
      session.hidePeople({priya.id});
      expect(calls.map((c) => c.method), ['open', 'message']);
      expect(last()['id'], '1');
      expect(last()['notify'], isFalse);
    },
  );

  test('a long chat sends each message once', () {
    for (var i = 0; i < 250; i++) {
      session.roomChat.add(message('$i', priya, 'hi'));
    }
    expect(ids().length, 250);
    expect(calls.where((c) => c.method == 'open').length, 1);
  });

  test('closing the room clears its chat, but not a newer room', () {
    final next = BackgroundChat(session);
    calls.clear();
    chat.dispose();
    expect(calls, isEmpty);
    next.dispose();
    expect(calls.single.method, 'close');
  });
}
