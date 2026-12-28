import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/companion_room.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

const _me = Member(id: 'me', name: 'Ash');
const _other = Member(id: 'other', name: 'Priya');

class _Socket extends PartyClient {
  _Socket() : super(uri: () async => Uri.parse('ws://test'));
  final frames = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];

  @override
  ConnectionStatus currentStatus = ConnectionStatus.connected;
  @override
  Stream<ServerMessage> get messages => frames.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  void start() {}
  @override
  void send(Map<String, Object?> message) => sent.add(message);

  void connection(ConnectionStatus next) {
    currentStatus = next;
    statuses.add(next);
  }

  void welcome({String title = 'Episode 1', int version = 1}) {
    frames.add(
      Welcome(
        you: _me,
        host: _other.id,
        members: const [_me, _other],
        state: PlaybackState(
          mediaId: 'nf:series',
          mediaTitle: title,
          playing: false,
          position: 60,
          refTime: 10000,
          rate: 1,
          version: version,
        ),
        serverNow: 10000,
      ),
    );
  }

  @override
  Future<void> close() async {
    await frames.close();
    await statuses.close();
    await super.close();
  }
}

class _Session extends PartySession {
  _Session(_Socket socket) : super('ABCDEFGH', socket) {
    socket.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    socket.connection(ConnectionStatus.connected);
  }
  int now = 10000;
  @override
  int serverNow() => now;
}

void main() {
  Future<(_Socket, _Session)> mount(WidgetTester tester) async {
    final socket = _Socket();
    final session = _Session(socket);
    socket.welcome();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: session,
              builder: (_, _) => CompanionPanel(session: session),
            ),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Manual time'));
    await tester.pump();
    await tester.tap(find.text('Manual time'));
    await tester.pump();
    return (socket, session);
  }

  testWidgets('reports age and become visibly and accessibly historical', (
    tester,
  ) async {
    final (socket, session) = await mount(tester);
    socket.frames.add(const PositionReport(from: 'other', pos: 64, at: 10000));
    await tester.pump();
    expect(find.text('Priya +4s'), findsOneWidget);
    expect(find.text('Reported just now'), findsOneWidget);

    session.now += 29000;
    await tester.pump(const Duration(seconds: 29));
    expect(find.text('Reported 29s ago'), findsOneWidget);
    expect(find.textContaining('Older report'), findsNothing);

    session.now += 1000;
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Older report · 30s ago'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Priya +4s, Older report · 30s ago'),
      findsOneWidget,
    );

    session.now += 60000;
    await tester.pump(const Duration(seconds: 60));
    expect(find.text('Older report · 1m 30s ago'), findsOneWidget);
    expect(find.text('Priya +4s'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'refresh sends the adjusted position and waits for a new report',
    (tester) async {
      final (socket, session) = await mount(tester);
      socket.frames.add(const PositionReport(from: 'me', pos: 60, at: 10000));
      session.now += 30000;
      await tester.pump();
      await tester.tap(find.text('+10'));
      await tester.pump();
      await tester.tap(find.text('Refresh my report'));
      expect(socket.sent, [Outgoing.at(70)]);
      await tester.pump();
      expect(find.text('Older report · 30s ago'), findsOneWidget);

      socket.frames.add(PositionReport(from: 'me', pos: 70, at: session.now));
      await tester.pump();
      expect(find.text('You +10s'), findsOneWidget);
      expect(find.text('Reported just now'), findsOneWidget);
      expect(find.textContaining('Older report'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('uncalibrated reports never look freshly confirmed', (
    tester,
  ) async {
    final (socket, session) = await mount(tester);
    session.client.clock.reset();
    socket.frames.add(const PositionReport(from: 'other', pos: 60, at: 10000));
    await tester.pump();
    expect(find.text('Report time unavailable'), findsOneWidget);
    expect(find.text('Reported just now'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a reconnect between frames invalidates the open manual editor', (
    tester,
  ) async {
    final (socket, _) = await mount(tester);
    await tester.tap(find.byTooltip('Edit manual time'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '42:18');
    await tester.pump();
    final confirm = tester
        .widget<TextButton>(find.widgetWithText(TextButton, 'Use time'))
        .onPressed!;
    socket.connection(ConnectionStatus.reconnecting);
    socket.connection(ConnectionStatus.connected);
    socket.welcome();
    confirm();
    await tester.pumpAndSettle();
    expect(find.text('42:18'), findsNothing);
    expect(socket.sent, isEmpty);
    await tester.tap(find.text('I’m here'));
    expect(socket.sent, [Outgoing.at(60)]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a future report timestamp never looks freshly confirmed', (
    tester,
  ) async {
    final (socket, _) = await mount(tester);
    socket.frames.add(const PositionReport(from: 'other', pos: 60, at: 11000));
    await tester.pump();
    expect(find.text('Report time unavailable'), findsOneWidget);
    expect(find.text('Reported just now'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('report age and refresh stay readable at narrow large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 2532);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final (socket, session) = await mount(tester);
    socket.frames.add(const PositionReport(from: 'me', pos: 60, at: 10000));
    session.now += 90000;
    await tester.pump();
    await tester.ensureVisible(find.text('Older report · 1m 30s ago'));
    expect(tester.takeException(), isNull);
    final age = tester.widget<Text>(find.text('Older report · 1m 30s ago'));
    expect(age.maxLines, isNull);
    await tester.ensureVisible(find.text('Refresh my report'));
    await tester.tap(find.text('Refresh my report'));
    expect(socket.sent, [Outgoing.at(60)]);
    expect(
      tester.getSize(find.text('Refresh my report')).height,
      greaterThan(0),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reconnect keeps prior observations historical until refreshed', (
    tester,
  ) async {
    final (socket, session) = await mount(tester);
    socket.frames.add(const PositionReport(from: 'me', pos: 60, at: 10000));
    await tester.pump();
    final refresh = tester
        .widget<GlassPillButton>(
          find.widgetWithText(GlassPillButton, 'Refresh my report'),
        )
        .onPressed!;
    socket.connection(ConnectionStatus.reconnecting);
    await tester.pump();
    refresh();
    expect(find.text('Before reconnect · just now'), findsOneWidget);
    expect(
      tester.getSemantics(find.text('Refresh my report')),
      matchesSemantics(
        label: 'Refresh my report',
        hint: 'Share your adjusted position in the streaming app',
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
      ),
    );
    await tester.tap(find.text('Refresh my report'));
    expect(socket.sent, isEmpty);
    socket.connection(ConnectionStatus.connected);
    socket.welcome();
    await tester.pump();
    expect(find.text('Before reconnect · just now'), findsOneWidget);
    await tester.tap(find.text('Refresh my report'));
    expect(socket.sent, [Outgoing.at(60)]);
    session.now += 1000;
    socket.frames.add(PositionReport(from: 'me', pos: 60, at: session.now));
    await tester.pump();
    expect(find.text('Before reconnect · just now'), findsNothing);
    expect(find.text('Reported just now'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('episode changes and departures remove previous report labels', (
    tester,
  ) async {
    final (socket, session) = await mount(tester);
    socket.frames.add(const PositionReport(from: 'other', pos: 64, at: 10000));
    await tester.pump();
    expect(find.text('Reported just now'), findsOneWidget);
    socket.welcome(title: 'Episode 2', version: 2);
    await tester.pump();
    expect(find.text('Episode 2'), findsOneWidget);
    expect(find.text('Priya +4s'), findsNothing);
    socket.frames.add(const PositionReport(from: 'other', pos: 62, at: 10000));
    await tester.pump();
    expect(find.text('Priya +2s'), findsOneWidget);
    socket.frames.add(const MembersUpdate([_me], host: 'me'));
    await tester.pump();
    socket.frames.add(const MembersUpdate([_me, _other], host: 'me'));
    await tester.pump();
    expect(find.textContaining('Reported'), findsNothing);
    expect(session.positionReports, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a reconnect between frames still marks retained reports historical',
    (tester) async {
      final (socket, _) = await mount(tester);
      socket.frames.add(const PositionReport(from: 'me', pos: 60, at: 10000));
      await tester.pump();
      socket.connection(ConnectionStatus.reconnecting);
      socket.connection(ConnectionStatus.connected);
      socket.welcome();
      await tester.pump();
      expect(find.text('Before reconnect · just now'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a previous episode refresh callback cannot submit its position',
    (tester) async {
      final (socket, _) = await mount(tester);
      socket.frames.add(const PositionReport(from: 'me', pos: 60, at: 10000));
      await tester.pump();
      final refresh = tester
          .widget<GlassPillButton>(
            find.widgetWithText(GlassPillButton, 'Refresh my report'),
          )
          .onPressed!;
      socket.welcome(title: 'Episode 2', version: 2);
      refresh();
      expect(socket.sent, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a replacement session starts without the old manual adjustment',
    (tester) async {
      final (_, session) = await mount(tester);
      final current = ValueNotifier<PartySession>(session);
      addTearDown(current.dispose);
      await tester.pumpWidget(
        app(
          await testPrefs(),
          Scaffold(
            body: ValueListenableBuilder<PartySession>(
              valueListenable: current,
              builder: (_, room, _) => CompanionPanel(session: room),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Manual time'));
      await tester.pump();
      await tester.tap(find.text('+10'));
      await tester.pump();
      final previousReport = tester
          .widget<GlassPillButton>(
            find.widgetWithText(GlassPillButton, 'I’m here'),
          )
          .onPressed!;
      final nextSocket = _Socket();
      final next = _Session(nextSocket);
      nextSocket.welcome();
      addTearDown(next.dispose);
      current.value = next;
      await tester.pump();
      previousReport();
      expect(nextSocket.sent, isEmpty);
      await tester.tap(find.text('Manual time'));
      await tester.pump();
      await tester.tap(find.text('I’m here'));
      expect(nextSocket.sent, [Outgoing.at(60)]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
