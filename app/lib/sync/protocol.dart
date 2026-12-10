/// Watch party wire protocol v1. Mirrors server/src/protocol.ts; keep in step.
library;

const protocolVersion = 1;

/// A countdown starts playback this long after the server accepts it.
const countdownMs = 3500;
const maxTitleLength = 100;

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
  final String id;
  final Member from;
  final String text;
  final int at;
}

/// Server → client messages.
sealed class ServerMessage {
  const ServerMessage();

  static ServerMessage? fromJson(Map<String, dynamic> j) {
    List<Member> members(Object? l) => (l as List)
        .map((m) => Member.fromJson(m as Map<String, dynamic>))
        .toList();
    switch (j['t']) {
      case 'welcome':
        return Welcome(
          you: Member.fromJson(j['you'] as Map<String, dynamic>),
          host: j['host'] as String?,
          state: PlaybackState.fromJson(j['state'] as Map<String, dynamic>),
          members: members(j['members']),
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
        return ChatReceived(
          ChatMessage(
            id: j['id'] as String,
            from: Member.fromJson(j['from'] as Map<String, dynamic>),
            text: j['text'] as String,
            at: (j['at'] as num).toInt(),
          ),
        );
      case 'at':
        return PositionReport(
          from: j['from'] as String,
          pos: (j['pos'] as num).toDouble(),
          at: (j['at'] as num).toInt(),
        );
      case 'err':
        return ServerError(j['code'] as String, j['msg'] as String);
      case 'voice':
        return VoiceUpdate(
          (j['peers'] as List)
              .map((p) => VoicePeer.fromJson(p as Map<String, dynamic>))
              .toList(),
        );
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
    required this.serverNow,
  });
  final Member you;
  final String? host;
  final PlaybackState state;
  final List<Member> members;
  final int serverNow;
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
  const ChatReceived(this.message);
  final ChatMessage message;
}

/// A member in voice, and where to pull their mic from.
class VoicePeer {
  const VoicePeer({
    required this.userId,
    required this.session,
    required this.track,
  });
  final String userId;
  final String session;
  final String track;

  factory VoicePeer.fromJson(Map<String, dynamic> j) => VoicePeer(
    userId: j['userId'] as String,
    session: j['session'] as String,
    track: j['track'] as String,
  );
}

class VoiceUpdate extends ServerMessage {
  const VoiceUpdate(this.peers);
  final List<VoicePeer> peers;
}

/// Companion mode: a member's self-reported position [pos] ("I'm at
/// 12:34"), as of server time [at].
class PositionReport extends ServerMessage {
  const PositionReport({
    required this.from,
    required this.pos,
    required this.at,
  });
  final String from;
  final double pos;
  final int at;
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
  static Map<String, Object?> load(String mediaId, {String? title}) => {
    't': 'ctl',
    'op': 'load',
    'mediaId': mediaId,
    'title': ?title,
  };

  /// Companion mode (host): everyone presses play together in 3-2-1,
  /// from [pos] (default: where the room is).
  static Map<String, Object?> countdown([double? pos]) => {
    't': 'ctl',
    'op': 'countdown',
    'pos': ?pos,
  };

  /// Companion mode: "I'm at [pos] seconds" in my own streaming app.
  static Map<String, Object?> at(double pos) => {'t': 'at', 'pos': pos};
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

  /// Announce where this member's mic is published; nulls mean "left voice".
  static Map<String, Object?> voice(String? session, String? track) => {
    't': 'voice',
    'session': session,
    'track': track,
  };
  static Map<String, Object?> handOver(String userId) => {
    't': 'host',
    'to': userId,
  };
}
