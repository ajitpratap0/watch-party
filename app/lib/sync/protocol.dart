/// Watch party wire protocol v1. Mirrors server/src/protocol.ts; keep in step.
library;

const protocolVersion = 1;

/// Most distinct people in one party; one person on two devices counts once.
const maxMembers = 8;

/// Close code the server uses to turn someone away from a full room, right
/// after an `err` with code [ErrorCodes.roomFull].
const roomFullCloseCode = 4002;

/// Why the server closed a room to this account for good. Mirrors
/// TURNED_AWAY_CLOSE_CODES: an `err` carries [code], then the socket closes.
enum RoomClosure {
  removed('removed', 4003),
  ended('party_ended', 4004),
  unavailable('unavailable', 4005);

  const RoomClosure(this.code, this.closeCode);
  final String code;
  final int closeCode;

  static RoomClosure? of({String? code, int? closeCode}) {
    for (final c in values) {
      if (c.code == code || c.closeCode == closeCode) return c;
    }
    return null;
  }
}

/// A room lookup showed that connecting again can't help.
class RoomClosedException implements Exception {
  const RoomClosedException(this.reason);
  final RoomClosure reason;
}

/// The reactions anyone can send (server REACTIONS); anything else is refused.
const reactions = ['❤️', '😂', '😮', '😢', '🔥', '👏', '🎉', '👍'];

/// `code` values of [ServerError].
abstract final class ErrorCodes {
  static const badMessage = 'bad_message';
  static const notHost = 'not_host';
  static const rateLimited = 'rate_limited';
  static const tooLong = 'too_long';
  static const notYourSession = 'not_your_session';
  static const roomFull = 'room_full';
  static const chatDisabled = 'chat_disabled';
  static const voiceDisabled = 'voice_disabled';
}

/// A countdown starts playback this long after the server accepts it.
const countdownMs = 3500;
const longCountdownMs = 15000;
const maxReportPosition = 48 * 3600;

/// Furthest behind a screen can be in a live match (server MAX_DELAY_S).
const maxMatchDelay = 180;
const maxOver = 20;
const maxTitleLength = 100;

/// Maximum trimmed chat length in UTF-16 code units, matching the server.
const maxChatLength = 500;

class PlaybackState {
  const PlaybackState({
    required this.mediaId,
    required this.playing,
    required this.position,
    required this.refTime,
    required this.rate,
    required this.version,
    this.mediaTitle,
  });

  /// YouTube video id, or a companion id like "nf:80100172"; null before
  /// anything is loaded.
  final String? mediaId;
  final bool playing;

  /// Seconds into the media at [refTime].
  final double position;

  /// Server clock (ms since epoch) at which [position] was true.
  final int refTime;
  final double rate;
  final int version;

  /// Human title for companion-mode media; null if not given.
  final String? mediaTitle;

  static const empty = PlaybackState(
    mediaId: null,
    playing: false,
    position: 0,
    refTime: 0,
    rate: 1,
    version: 0,
  );

  factory PlaybackState.fromJson(Map<String, dynamic> j) => PlaybackState(
    mediaId: j['mediaId'] as String?,
    playing: j['playing'] as bool,
    position: (j['position'] as num).toDouble(),
    refTime: (j['refTime'] as num).toInt(),
    rate: (j['rate'] as num).toDouble(),
    version: (j['version'] as num).toInt(),
    mediaTitle: j['mediaTitle'] as String?,
  );

  /// Where playback should be at server time [serverNowMs]. A [refTime] in
  /// the future is a pending countdown: playback holds at [position].
  double expectedPosition(int serverNowMs) {
    if (!playing) return position;
    final dt = serverNowMs > refTime ? serverNowMs - refTime : 0;
    final p = position + dt / 1000 * rate;
    return p < 0 ? 0 : p;
  }

  /// Milliseconds until a pending countdown starts playback; 0 when none.
  int countdownRemaining(int serverNowMs) =>
      playing && refTime > serverNowMs ? refTime - serverNowMs : 0;
}

class Member {
  const Member({required this.id, required this.name, this.image});
  final String id;
  final String name;
  final String? image;

  factory Member.fromJson(Map<String, dynamic> j) => Member(
    id: j['id'] as String,
    name: j['name'] as String,
    image: j['image'] as String?,
  );
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.from,
    required this.text,
    required this.at,
  });
  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
    id: j['id'] as String,
    from: Member.fromJson(j['from'] as Map<String, dynamic>),
    text: j['text'] as String,
    at: (j['at'] as num).toInt(),
  );
  final String id;
  final Member from;
  final String text;
  final int at;
}

/// One phone publishing its mic to the SFU (keyed by connection).
class VoicePeer {
  const VoicePeer({
    required this.conn,
    required this.userId,
    required this.sessionId,
    required this.track,
    required this.muted,
  });
  final String conn;
  final String userId;
  final String sessionId;
  final String track;
  final bool muted;

  /// Identity of the published track: pulls are keyed by this.
  String get key => '$sessionId/$track';

  factory VoicePeer.fromJson(Map<String, dynamic> j) => VoicePeer(
    conn: j['conn'] as String,
    userId: j['userId'] as String,
    sessionId: j['sessionId'] as String,
    track: j['track'] as String,
    muted: j['muted'] as bool,
  );
}

/// Server → client messages.
sealed class ServerMessage {
  const ServerMessage();

  static ServerMessage? fromJson(Map<String, dynamic> j) {
    List<Member> members(Object? l) => (l as List)
        .map((m) => Member.fromJson(m as Map<String, dynamic>))
        .toList();
    List<VoicePeer> peers(Object? l) => ((l as List?) ?? const [])
        .map((p) => VoicePeer.fromJson(p as Map<String, dynamic>))
        .toList();
    switch (j['t']) {
      case 'welcome':
        return Welcome(
          you: Member.fromJson(j['you'] as Map<String, dynamic>),
          host: j['host'] as String?,
          state: PlaybackState.fromJson(j['state'] as Map<String, dynamic>),
          members: members(j['members']),
          voice: peers(j['voice']),
          appId: switch (j['appId']) {
            final String id => id,
            _ => null,
          },
          // A legacy welcome omits these fields. Invalid flags never grant access.
          chatOn: j.containsKey('chatOn') ? j['chatOn'] == true : null,
          voiceOn: j.containsKey('voiceOn') ? j['voiceOn'] == true : null,
          watchTogether: j['watchTogether'] == true,
          creator: switch (j['creator']) {
            final String id => id,
            _ => null,
          },
          holds: j['holds'] == true,
          voiceCalls: j['sfu'] == true,
          matches: j['matches'] == true,
          chatSince: (j['chatSince'] as num?)?.toInt(),
          serverNow: (j['now'] as num).toInt(),
        );
      case 'pong':
        return Pong(
          clientSent: (j['c'] as num).toInt(),
          serverTime: (j['s'] as num).toInt(),
        );
      case 'state':
        return StateUpdate(
          PlaybackState.fromJson(j['state'] as Map<String, dynamic>),
          by: j['by'] as String,
        );
      case 'members':
        return MembersUpdate(members(j['members']), host: j['host'] as String?);
      case 'chat':
        return ChatReceived(ChatMessage.fromJson(j));
      case 'missed':
        return MissedChat([
          for (final m in j['messages'] as List)
            ChatMessage.fromJson(m as Map<String, dynamic>),
        ]);
      case 'voice':
        return VoiceUpdate(peers(j['peers']));
      case 'sfu':
        return VoiceReply(
          id: j['id'] as int,
          status: j['status'] as int,
          body: j['body'] as Map<String, dynamic>,
        );
      case 'react':
        return ReactionReceived(
          from: j['from'] as String,
          emoji: j['e'] as String,
          at: (j['at'] as num).toInt(),
        );
      case 'watch':
        return WatchSnapshot.fromJson(j);
      case 'match':
        return MatchUpdate.fromJson(j);
      case 'hold':
        return RoomHold(
          version: j['version'] as int,
          from: (j['from'] as List).cast<String>().toList(growable: false),
        );
      case 'at':
        return PositionReport(
          version: j.containsKey('version') ? j['version'] as int : null,
          from: j['from'] as String,
          pos: (j['pos'] as num).toDouble(),
          at: (j['at'] as num).toInt(),
        );
      case 'err':
        return ServerError(j['code'] as String, j['msg'] as String);
    }
    return null;
  }
}

class Welcome extends ServerMessage {
  const Welcome({
    required this.you,
    required this.host,
    required this.state,
    required this.members,
    this.voice = const [],
    this.appId,
    this.chatOn,
    this.voiceOn,
    this.watchTogether = false,
    this.creator,
    this.holds = false,
    this.voiceCalls = false,
    this.matches = false,
    this.chatSince,
    required this.serverNow,
  });
  final Member you;
  final String? host;
  final PlaybackState state;
  final List<Member> members;
  final List<VoicePeer> voice;
  final String? appId;
  final bool? chatOn;
  final bool? voiceOn;
  final bool watchTogether;

  /// Who made the room; null from an older server.
  final String? creator;

  /// The server can pause the room while someone sees an ad.
  final bool holds;

  /// The server answers voice signalling on this socket.
  final bool voiceCalls;

  /// The server can keep each person's delay in a live match.
  final bool matches;

  /// The room can replay all chat from this server time on, and does so in a
  /// [MissedChat] right after this. Null for someone new or an older server.
  final int? chatSince;
  final int serverNow;
}

class VoiceUpdate extends ServerMessage {
  const VoiceUpdate(this.peers);
  final List<VoicePeer> peers;
}

/// The answer to [Outgoing.voiceCall] number [id], with an HTTP-style status.
class VoiceReply extends ServerMessage {
  const VoiceReply({
    required this.id,
    required this.status,
    required this.body,
  });
  final int id;
  final int status;
  final Map<String, dynamic> body;
}

class Pong extends ServerMessage {
  const Pong({required this.clientSent, required this.serverTime});
  final int clientSent;
  final int serverTime;
}

class StateUpdate extends ServerMessage {
  const StateUpdate(this.state, {required this.by});
  final PlaybackState state;
  final String by;
}

class MembersUpdate extends ServerMessage {
  const MembersUpdate(this.members, {required this.host});
  final List<Member> members;
  final String? host;
}

class ChatReceived extends ServerMessage {
  const ChatReceived(this.message, {this.replayed = false});
  final ChatMessage message;

  /// Said while this phone was away.
  final bool replayed;
}

/// Recent chat for someone returning, oldest first. Some may be known already.
class MissedChat extends ServerMessage {
  const MissedChat(this.messages);
  final List<ChatMessage> messages;
}

/// A reaction from user [from] (sent to everyone, the sender too).
class ReactionReceived extends ServerMessage {
  const ReactionReceived({
    required this.from,
    required this.emoji,
    required this.at,
  });
  final String from;
  final String emoji;

  /// Server time (ms).
  final int at;
}

typedef WatchReadiness = ({String from, String status, int expiresAt});

class PauseRequest {
  const PauseRequest({
    required this.from,
    required this.id,
    required this.expiresAt,
  });
  final String from;
  final String id;
  final int expiresAt;
}

/// Full, recipient-specific replacement of the live Netflix check-ins and
/// requests. A malformed snapshot must never partially replace a valid one.
class WatchSnapshot extends ServerMessage {
  const WatchSnapshot({
    required this.version,
    required this.host,
    required this.ready,
    required this.requests,
  });

  final int version;
  final String? host;
  final List<WatchReadiness> ready;
  final List<PauseRequest> requests;

  static const _maxSafeInteger = 9007199254740991; // Number.MAX_SAFE_INTEGER
  static final _validRequestId = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');

  factory WatchSnapshot.fromJson(Map<String, dynamic> j) {
    List<T> entries<T>(
      String key,
      String field,
      T Function(String, String, int) build,
    ) {
      final items = j[key] as List;
      if (items.length > maxMembers) throw const FormatException();
      final seen = <String>{};
      return items
          .map((item) {
            final entry = item as Map<String, dynamic>;
            final from = entry['from'] as String;
            final expiresAt = entry['expiresAt'] as int;
            if (from.isEmpty ||
                !seen.add(from) ||
                expiresAt < 0 ||
                expiresAt > _maxSafeInteger) {
              throw const FormatException();
            }
            return build(from, entry[field] as String, expiresAt);
          })
          .toList(growable: false);
    }

    final requestIds = <String>{};
    return WatchSnapshot(
      version: j['version'] as int,
      host: j['host'] as String?,
      ready: entries('ready', 'status', (from, status, expiresAt) {
        if (status != 'ready' && status != 'wait') {
          throw const FormatException();
        }
        return (from: from, status: status, expiresAt: expiresAt);
      }),
      requests: entries('requests', 'id', (from, id, expiresAt) {
        if (!_validRequestId.hasMatch(id) || !requestIds.add(id)) {
          throw const FormatException();
        }
        return PauseRequest(from: from, id: id, expiresAt: expiresAt);
      }),
    );
  }
}

/// Who the room is waiting for, usually because YouTube is showing them an
/// ad. It only applies while the playback state has this [version].
class RoomHold extends ServerMessage {
  const RoomHold({required this.version, required this.from});
  final int version;

  /// User ids.
  final List<String> from;
}

/// A live match: how many seconds each person's screen runs behind the
/// earliest one, and the line-up in progress. People who haven't said are
/// missing from [delays].
class MatchUpdate extends ServerMessage {
  const MatchUpdate({this.delays = const {}, this.line});
  final Map<String, double> delays;
  final LineUp? line;

  factory MatchUpdate.fromJson(Map<String, dynamic> j) => MatchUpdate(
    delays: {
      for (final MapEntry(:key, :value)
          in (j['delays'] as Map<String, dynamic>).entries)
        key: (value as num).toDouble(),
    },
    line: switch (j['line']) {
      final Map<String, dynamic> line => LineUp(
        id: line['id'] as String,
        over: (line['over'] as num).toInt(),
        by: line['by'] as String,
        until: (line['until'] as num).toInt(),
        tapped: (line['tapped'] as List).cast<String>().toSet(),
      ),
      _ => null,
    },
  );
}

/// Everyone taps when they see the first ball of the same [over].
class LineUp {
  const LineUp({
    required this.id,
    required this.over,
    required this.by,
    required this.until,
    this.tapped = const {},
  });
  final String id;
  final int over;
  final String by;

  /// Server time (ms) when it gives up.
  final int until;
  final Set<String> tapped;
}

/// Companion mode: a member's self-reported position [pos] ("I'm at
/// 12:34"), as of server time [at].
class PositionReport extends ServerMessage {
  const PositionReport({
    this.version,
    required this.from,
    required this.pos,
    required this.at,
  });
  final String from;
  final double pos;
  final int at;
  final int? version;
}

class ServerError extends ServerMessage {
  const ServerError(this.code, this.message);
  final String code;
  final String message;
}

/// Client → server messages, as JSON maps.
/// Host reports ([Outgoing.play], [Outgoing.pause], [Outgoing.seek],
/// [Outgoing.heartbeat]) can carry `at`: the server-clock time (ms) when `pos`
/// was read. The server adds the time the message spent on the network.
abstract final class Outgoing {
  static Map<String, Object?> ping(int clientNowMs) => {
    't': 'ping',
    'c': clientNowMs,
  };
  static Map<String, Object?> play([double? pos, int? at]) => {
    't': 'ctl',
    'op': 'play',
    'pos': ?pos,
    'at': ?at,
  };
  static Map<String, Object?> pause([double? pos, int? at]) => {
    't': 'ctl',
    'op': 'pause',
    'pos': ?pos,
    'at': ?at,
  };
  static Map<String, Object?> seek(double pos, [int? at]) => {
    't': 'ctl',
    'op': 'seek',
    'pos': pos,
    'at': ?at,
  };

  /// [title]: a human title, for companion-mode media (max 100 chars).
  static Map<String, Object?> load(
    String mediaId, {
    String? title,
    double? position,
  }) => {
    't': 'ctl',
    'op': 'load',
    'mediaId': mediaId,
    'title': ?title,
    'pos': ?position,
  };

  /// Companion mode (host): everyone presses play together in 3-2-1,
  /// from [pos] (default: where the room is).
  static Map<String, Object?> countdown([double? pos]) => {
    't': 'ctl',
    'op': 'countdown',
    'pos': ?pos,
  };

  /// Companion mode: "I'm at [pos] seconds" in my own streaming app.
  static Map<String, Object?> at(double pos, {int? version}) => {
    't': 'at',
    'pos': pos,
    'version': ?version,
  };

  static Map<String, Object?> watch(
    String op,
    int version, {
    String? status,
    String? host,
    String? id,
    int? delayMs,
    double? pos,
  }) => {
    't': 'watch',
    'op': op,
    'version': version,
    'status': ?status,
    'host': ?host,
    'id': ?id,
    'delayMs': ?delayMs,
    'pos': ?pos,
  };

  /// This phone is stuck on an ad near [pos]; ask the room to wait.
  static Map<String, Object?> hold(int version, {double? pos}) => {
    't': 'hold',
    'on': true,
    'version': version,
    'pos': ?pos,
  };

  /// This phone's video is moving again.
  static Map<String, Object?> holdDone({double? pos, int? at}) => {
    't': 'hold',
    'on': false,
    'pos': ?pos,
    'at': ?at,
  };

  /// Live match: my screen runs [seconds] behind; null when I don't know.
  static Map<String, Object?> matchDelay(double? seconds) => {
    't': 'match',
    'op': 'delay',
    's': seconds,
  };
  static Map<String, Object?> lineUp(int over) => {
    't': 'match',
    'op': 'line',
    'over': over,
  };

  /// I saw the ball at server time [at].
  static Map<String, Object?> lineUpTap(String id, [int? at]) => {
    't': 'match',
    'op': 'tap',
    'id': id,
    'at': ?at,
  };
  static Map<String, Object?> lineUpStop(String id) => {
    't': 'match',
    'op': 'stop',
    'id': id,
  };

  static Map<String, Object?> rate(double rate) => {
    't': 'ctl',
    'op': 'rate',
    'rate': rate,
  };
  static Map<String, Object?> heartbeat(double pos, bool live, [int? at]) => {
    't': 'hb',
    'pos': pos,
    'playing': live,
    'at': ?at,
  };
  static Map<String, Object?> chat(String text) => {'t': 'chat', 'text': text};

  /// A quick reaction; [emoji] must be one of [reactions].
  static Map<String, Object?> react(String emoji) => {'t': 'react', 'e': emoji};
  static Map<String, Object?> handOver(String userId) => {
    't': 'host',
    'to': userId,
  };
  static Map<String, Object?> voice({
    required String sessionId,
    required String track,
    required bool muted,
  }) => {'t': 'voice', 'sessionId': sessionId, 'track': track, 'muted': muted};

  /// One voice signalling call; [VoiceReply] answers it with the same [id].
  static Map<String, Object?> voiceCall(
    int id,
    String op,
    Map<String, Object?> body,
  ) => {'t': 'sfu', 'id': id, 'op': op, 'body': body};
  static Map<String, Object?> voiceLeave() => {'t': 'voice', 'leave': true};
}
