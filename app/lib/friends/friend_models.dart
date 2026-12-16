/// Friends data from GET /api/friends.
library;

DateTime _ms(Object? v) =>
    DateTime.fromMillisecondsSinceEpoch((v as num).toInt());

/// Where a friend is right now.
sealed class FriendPresence {
  const FriendPresence();

  factory FriendPresence.fromJson(Map<String, dynamic>? j) {
    if (j != null && j['state'] == 'watching') {
      return Watching(
        partyId: j['partyId'] as String,
        partyTitle: j['partyTitle'] as String,
        since: _ms(j['since']),
      );
    }
    final last = j?['lastSeenAt'];
    return Offline(lastSeenAt: last == null ? null : _ms(last));
  }
}

/// In a party: [partyId] is the room code to join.
class Watching extends FriendPresence {
  const Watching({
    required this.partyId,
    required this.partyTitle,
    required this.since,
  });
  final String partyId;
  final String partyTitle;
  final DateTime since;
}

/// Not in a party. [lastSeenAt] is null if never seen in one.
class Offline extends FriendPresence {
  const Offline({this.lastSeenAt});
  final DateTime? lastSeenAt;
}

class Friend {
  const Friend({
    required this.id,
    required this.name,
    this.image,
    this.presence = const Offline(),
  });
  final String id;
  final String name;
  final String? image;
  final FriendPresence presence;

  bool get watching => presence is Watching;

  factory Friend.fromJson(Map<String, dynamic> j) => Friend(
    id: j['id'] as String,
    name: (j['name'] as String?) ?? 'Guest',
    image: j['image'] as String?,
    presence: FriendPresence.fromJson(j['presence'] as Map<String, dynamic>?),
  );
}

/// A pending request, incoming or outgoing.
class FriendRequest {
  const FriendRequest({
    required this.id,
    required this.name,
    this.image,
    required this.createdAt,
  });
  final String id;
  final String name;
  final String? image;
  final DateTime createdAt;

  factory FriendRequest.fromJson(Map<String, dynamic> j) => FriendRequest(
    id: j['id'] as String,
    name: (j['name'] as String?) ?? 'Guest',
    image: j['image'] as String?,
    createdAt: _ms(j['createdAt']),
  );
}

class FriendsData {
  const FriendsData({
    required this.code,
    this.friends = const [],
    this.incoming = const [],
    this.outgoing = const [],
  });

  /// Your own friend code, to share.
  final String code;
  final List<Friend> friends;
  final List<FriendRequest> incoming;
  final List<FriendRequest> outgoing;

  List<Friend> get watching => [
    for (final f in friends)
      if (f.watching) f,
  ];

  static List<T> _list<T>(Object? v, T Function(Map<String, dynamic>) f) => [
    for (final e in (v as List?) ?? const []) f(e as Map<String, dynamic>),
  ];

  factory FriendsData.fromJson(Map<String, dynamic> j) => FriendsData(
    code: j['code'] as String,
    friends: _list(j['friends'], Friend.fromJson),
    incoming: _list(j['incoming'], FriendRequest.fromJson),
    outgoing: _list(j['outgoing'], FriendRequest.fromJson),
  );
}

/// What POST /api/friends did: sent a request, or (they had asked you)
/// made you friends right away.
class AddFriendResult {
  const AddFriendResult({required this.accepted, required this.name});
  final bool accepted;
  final String name;

  factory AddFriendResult.fromJson(Map<String, dynamic> j) => AddFriendResult(
    accepted: j['status'] == 'accepted',
    name: ((j['user'] as Map?)?['name'] as String?) ?? 'Guest',
  );
}
