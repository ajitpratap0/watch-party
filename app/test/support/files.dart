import 'package:material_ui/material_ui.dart';
import 'package:watch_party/files/file_player.dart';
import 'package:watch_party/files/local_video.dart';

/// A video that plays on a clock the test controls.
class FakeFilePlayer implements FilePlayer {
  FakeFilePlayer({
    this.length = const Duration(hours: 2),
    this.clock = _still,
    this.seekTakes = 0,
    this.silent = false,
    this.broken = false,
  });
  static int _still() => 0;

  /// Milliseconds now.
  final int Function() clock;

  /// How long (ms) the picture stands still after a jump.
  int seekTakes;
  final bool broken;
  @override
  final Duration length;
  @override
  final bool silent;

  final _changes = ValueNotifier(0);
  final seeks = <double>[];
  final speeds = <double>[];
  double _at = 0;
  int _since = 0;
  double speed = 1;
  bool closed = false;
  @override
  bool playing = false;
  @override
  bool buffering = false;
  @override
  bool failed = false;

  double get now {
    final ms = clock() - _since;
    return playing && ms > 0 ? _at + ms / 1000 * speed : _at;
  }

  void _hold([int delay = 0]) {
    _at = now;
    _since = clock() + delay;
  }

  void fail() {
    failed = true;
    _changes.value++;
  }

  @override
  Future<void> open() async {
    if (broken) throw const FilePlayerException('This phone can’t play it.');
  }

  @override
  double get aspectRatio => 16 / 9;
  @override
  Listenable get changes => _changes;
  @override
  Future<double?> position() async => closed ? null : now;
  @override
  Future<void> play() async {
    // Before a jump has landed, playing doesn't make it land sooner.
    final wait = _since - clock();
    _hold(wait > 0 ? wait : 0);
    playing = true;
  }

  @override
  Future<void> pause() async {
    _hold();
    playing = false;
  }

  @override
  Future<void> seek(double seconds) async {
    seeks.add(seconds);
    _at = seconds;
    _since = clock() + seekTakes;
  }

  @override
  Future<void> setSpeed(double value) async {
    speeds.add(value);
    final wait = _since - clock();
    _hold(wait > 0 ? wait : 0);
    speed = value;
  }

  @override
  Widget picture() => const ColoredBox(color: Color(0xFF223344));
  @override
  Future<void> close() async => closed = true;
}

class FakePicker implements VideoPicker {
  FakePicker({this.file, this.supported = true});
  PickedFile? file;
  @override
  final bool supported;
  int asked = 0;

  @override
  Future<PickedFile?> pick() async {
    asked++;
    return file;
  }
}

PickedFile pickedFile([String name = 'Holiday.Film.2024.mp4']) =>
    (uri: Uri.parse('content://media/1'), name: name);

/// Wraps [child] so that files come from [picker] and play in [player].
Widget withFiles(
  Widget child, {
  required VideoPicker picker,
  required FilePlayer Function() player,
}) => FileAccessScope(
  access: FileAccess(picker: picker, player: (_) => player()),
  child: child,
);
