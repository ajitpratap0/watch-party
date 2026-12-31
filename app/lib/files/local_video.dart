/// Rooms where everyone plays their own copy of a video file. The file stays
/// on each phone; the room shares only a name, the length and the timing.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../sync/protocol.dart' show maxReportPosition, maxTitleLength;

/// `file:<length in ms>-<token>`. Mirrors FILE_ID in server/src/protocol.ts.
final _fileId = RegExp(r'^file:([1-9]\d{0,8})-[a-z0-9]{1,16}$');

bool isFileId(String? mediaId) => mediaId != null && _fileId.hasMatch(mediaId);

/// How long the host's copy is, or null when [mediaId] isn't a file.
Duration? fileLength(String? mediaId) {
  final ms = mediaId == null ? null : _fileId.firstMatch(mediaId)?.group(1);
  return ms == null ? null : Duration(milliseconds: int.parse(ms));
}

/// A video on this phone. [uri] is only ever used here, never sent.
class LocalVideo {
  const LocalVideo({
    required this.uri,
    required this.name,
    required this.length,
  });
  final Uri uri;
  final String name;
  final Duration length;

  bool get usable =>
      length > Duration.zero && length.inSeconds <= maxReportPosition;

  /// A new id for this video. The token only tells two picks apart.
  String mediaId(int nowMs) =>
      'file:${length.inMilliseconds}-${nowMs.toRadixString(36)}';

  /// "Holiday.Film.2024.mkv" as people would write it.
  String get title {
    final text = name
        .replaceFirst(RegExp(r'\.[A-Za-z0-9]{2,4}$'), '')
        .replaceAll(RegExp(r'[._\s]+'), ' ')
        .trim();
    return text.length <= maxTitleLength
        ? text
        : text.substring(0, maxTitleLength).trim();
  }
}

/// What the phone's own file picker returned, before it is opened.
typedef PickedFile = ({Uri uri, String name});

/// The phone's file picker. It needs no storage permission: the person hands
/// over one file. Swapped out in tests.
abstract class VideoPicker {
  bool get supported;

  /// Null when the person backs out. Throws [PlatformException] when the
  /// phone has no file picker.
  Future<PickedFile?> pick();
}

class PhoneVideoPicker implements VideoPicker {
  const PhoneVideoPicker();

  @visibleForTesting
  static const channel = MethodChannel('app.watchparty/video_picker');

  @override
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<PickedFile?> pick() async {
    final file = await channel.invokeMapMethod<String, Object?>('pick');
    final uri = Uri.tryParse(file?['uri'] as String? ?? '');
    if (uri == null || !uri.hasScheme) return null;
    return (uri: uri, name: file?['name'] as String? ?? '');
  }
}

/// Files opened since the app started, so leaving a room and coming back
/// doesn't ask for the same file again.
abstract final class OpenedVideos {
  static const _limit = 20;
  static final _byMedia = <String, LocalVideo>{};

  static LocalVideo? of(String mediaId) => _byMedia[mediaId];

  static void remember(String mediaId, LocalVideo video) {
    _byMedia
      ..remove(mediaId)
      ..[mediaId] = video;
    if (_byMedia.length > _limit) _byMedia.remove(_byMedia.keys.first);
  }

  static void forget(String mediaId) => _byMedia.remove(mediaId);
}
