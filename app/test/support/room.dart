import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

const roomMe = Member(id: 'me', name: 'Me');
const roomAsha = Member(id: 'asha', name: 'Asha');

/// A room socket whose server is the test.
class RoomClient extends PartyClient {
  RoomClient(this.onClose) : super(uri: () async => Uri.parse('ws://test'));
  final void Function() onClose;
  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];

  @override
  ConnectionStatus get currentStatus => ConnectionStatus.connected;
  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  void start() => statuses.add(currentStatus);
  @override
  void send(Map<String, Object?> message) => sent.add(message);
  @override
  Future<void> close() async {
    onClose();
    await super.close();
  }

  void welcome({
    String host = 'me',
    List<Member> members = const [roomMe, roomAsha],
    int serverNow = 0,
  }) => incoming.add(
    Welcome(
      you: roomMe,
      host: host,
      members: members,
      state: PlaybackState.empty,
      serverNow: serverNow,
    ),
  );
}

class RoomPlayer implements YoutubePlayerController {
  RoomPlayer(this.onClose);
  final Future<void> Function() onClose;
  int stops = 0;

  @override
  YoutubePlayerValue get value => YoutubePlayerValue();
  @override
  Stream<YoutubeVideoState> get videoStateStream => const Stream.empty();
  @override
  Stream<YoutubePlayerValue> get stream => const Stream.empty();
  @override
  Future<void> stopVideo() async => stops++;
  @override
  Future<void> close() => onClose();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Opens real rooms on fake sockets and players, and logs what they do.
class RoomLog {
  final events = <String>[];
  final clients = <String, RoomClient>{};
  final players = <String, RoomPlayer>{};

  /// Set to hold a player open while its room is being left.
  Future<void> Function() closePlayer = () async {};

  PartyScreen open(PartyScreen room) => PartyScreen.testing(
    api: room.api,
    code: room.code,
    title: room.title,
    app: room.app,
    initialVideoId: room.initialVideoId,
    chatOn: room.chatOn,
    voiceOn: room.voiceOn,
    clientFactory: () {
      events.add('${room.code} opened');
      return clients[room.code] = RoomClient(
        () => events.add('${room.code} left'),
      );
    },
    playerFactory: () => players[room.code] = RoomPlayer(() async {
      await closePlayer();
      events.add('${room.code} player closed');
    }),
    playerBuilder: (_) => const SizedBox.shrink(),
  );
}

/// Swaps the rooms that the join flow opens for ones from [log].
class RoomNavigator extends Navigator {
  const RoomNavigator({
    super.key,
    required this.log,
    required super.onGenerateRoute,
    super.observers,
  });
  final RoomLog log;

  @override
  NavigatorState createState() => _RoomNavigatorState();
}

class _RoomNavigatorState extends NavigatorState {
  Route<T> _swap<T>(Route<T> route) => MaterialPageRoute<T>(
    builder: (context) {
      final page = (route as MaterialPageRoute<T>).builder(context);
      return page is PartyScreen
          ? (widget as RoomNavigator).log.open(page)
          : page;
    },
  );

  @override
  Future<T?> pushReplacement<T extends Object?, TO extends Object?>(
    Route<T> newRoute, {
    TO? result,
  }) => super.pushReplacement<T, TO>(_swap(newRoute), result: result);

  @override
  Future<T?> pushAndRemoveUntil<T extends Object?>(
    Route<T> newRoute,
    RoutePredicate predicate,
  ) => super.pushAndRemoveUntil<T>(_swap(newRoute), predicate);
}
