import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'local_video.dart';

/// Why a file can't be watched here, in words for the person.
class FilePlayerException implements Exception {
  const FilePlayerException(this.message);
  final String message;
}

/// One video file on this phone. Swapped out in tests.
abstract class FilePlayer {
  /// Read the file. Throws [FilePlayerException] if this phone can't play it.
  Future<void> open();

  Duration get length;
  double get aspectRatio;
  bool get playing;
  bool get buffering;

  /// Playback broke after the file had opened.
  bool get failed;

  /// The file has sound this phone has no decoder for.
  bool get silent;

  /// Changes to any of the above.
  Listenable get changes;

  /// Seconds into the file right now; null once closed.
  Future<double?> position();
  Future<void> play();
  Future<void> pause();
  Future<void> seek(double seconds);
  Future<void> setSpeed(double speed);
  Widget picture();
  Future<void> close();
}

/// How the app reaches files on this phone. Tests replace both parts.
class FileAccess {
  const FileAccess({
    this.picker = const PhoneVideoPicker(),
    this.player = PhoneFilePlayer.new,
  });
  final VideoPicker picker;
  final FilePlayer Function(Uri uri) player;

  /// Let the person pick a file, and check that it plays here. Null when they
  /// back out; throws [FilePlayerException] when the file is no use.
  Future<LocalVideo?> choose({void Function()? onPicked}) async {
    final PickedFile? file;
    try {
      file = await picker.pick();
    } on PlatformException {
      throw const FilePlayerException('This phone has no file picker to open.');
    }
    if (file == null) return null;
    onPicked?.call();
    final trial = player(file.uri);
    try {
      await trial.open();
      final video = LocalVideo(
        uri: file.uri,
        name: file.name,
        length: trial.length,
      );
      if (!video.usable) throw const FilePlayerException(_cannotPlay);
      return video;
    } finally {
      await trial.close();
    }
  }
}

/// Lets tests and previews stand in for the phone's files.
class FileAccessScope extends InheritedWidget {
  const FileAccessScope({
    super.key,
    required this.access,
    required super.child,
  });
  final FileAccess access;

  static FileAccess of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<FileAccessScope>()?.access ??
      const FileAccess();

  @override
  bool updateShouldNotify(FileAccessScope oldWidget) => false;
}

const _cannotPlay = 'This phone can’t play that file. Try an MP4 copy.';

class PhoneFilePlayer implements FilePlayer {
  PhoneFilePlayer(Uri uri)
    : _video = VideoPlayerController.contentUri(
        uri,
        videoPlayerOptions: VideoPlayerOptions(
          // A voice call must not stop the film, nor the film the call.
          mixWithOthers: true,
          // FileSync stops and restarts it around the background itself.
          allowBackgroundPlayback: true,
        ),
      );
  final VideoPlayerController _video;
  bool _silent = false;
  bool _closed = false;

  @override
  Future<void> open() async {
    try {
      await _video.initialize().timeout(const Duration(seconds: 20));
    } catch (_) {
      throw const FilePlayerException(_cannotPlay);
    }
    // Sound alone means the picture's format isn't supported.
    if (_video.value.size.isEmpty) throw const FilePlayerException(_cannotPlay);
    try {
      final tracks = await _video.getAudioTracks();
      _silent = tracks.isNotEmpty && !tracks.any((track) => track.isSelected);
    } catch (_) {
      // Only a warning depends on this.
    }
  }

  @override
  Duration get length => _video.value.duration;
  @override
  double get aspectRatio => _video.value.aspectRatio;
  @override
  bool get playing => _video.value.isPlaying;
  @override
  bool get buffering => _video.value.isBuffering;
  @override
  bool get failed => _video.value.hasError;
  @override
  bool get silent => _silent;
  @override
  Listenable get changes => _video;

  @override
  Future<double?> position() async {
    final at = await _video.position;
    return at == null ? null : at.inMicroseconds / 1e6;
  }

  @override
  Future<void> play() => _video.play();
  @override
  Future<void> pause() => _video.pause();
  @override
  Future<void> seek(double seconds) =>
      _video.seekTo(Duration(milliseconds: (seconds * 1000).round()));
  @override
  Future<void> setSpeed(double speed) => _video.setPlaybackSpeed(speed);
  @override
  Widget picture() => VideoPlayer(_video);

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _video.dispose();
  }
}
