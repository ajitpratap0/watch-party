import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../apps/streaming_apps.dart';
import '../party/account_room_guard.dart';
import '../party/hold_banner.dart' show NoticeStrip;
import '../party/party_session.dart';
import '../party/reaction_overlay.dart';
import '../party/tv_mode.dart' show KeepAwake;
import '../prefs/app_prefs.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'file_player.dart';
import 'file_sync.dart';
import 'local_video.dart';

/// The host picks a video for the whole room and names it. False when they
/// back out. Throws [FilePlayerException] when the file is no use.
Future<bool> chooseRoomVideo(
  BuildContext context,
  PartySession session, {
  VoidCallback? onPicked,
}) async {
  final prefs = PrefsScope.of(context);
  final generation = prefs.accountGeneration;
  final video = await FileAccessScope.of(context).choose(onPicked: onPicked);
  if (video == null || !context.mounted) return false;
  final title = await showDialog<String>(
    context: context,
    builder: (_) => AccountRoomGuard(
      prefs: prefs,
      generation: generation,
      builder: (_, _) => _NameDialog(initial: video.title),
    ),
  );
  if (title == null || !context.mounted) return false;
  if (!session.ready || !session.isHost) return false;
  final id = video.mediaId(DateTime.now().millisecondsSinceEpoch);
  OpenedVideos.remember(id, video);
  session.load(id, title: title);
  return true;
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.initial});
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Name this video'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            maxLength: maxTitleLength,
            textCapitalization: TextCapitalization.sentences,
            onSubmitted: (_) => _done(),
          ),
          const HelperText(
            'Everyone in the room sees this name and the video’s length. '
            'The file stays on your phone.',
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      TextButton(onPressed: _done, child: const Text('Use this video')),
    ],
  );
}

/// The host's button in a file room that has no video yet.
class ChooseRoomVideo extends StatefulWidget {
  const ChooseRoomVideo({super.key, required this.session});
  final PartySession session;

  @override
  State<ChooseRoomVideo> createState() => _ChooseRoomVideoState();
}

class _ChooseRoomVideoState extends State<ChooseRoomVideo> {
  bool _busy = false;
  String? _error;

  Future<void> _choose() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await chooseRoomVideo(context, widget.session);
    } on FilePlayerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final supported = FileAccessScope.of(context).picker.supported;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (supported)
              PrimaryPill(
                label: 'Choose a video',
                icon: Icons.video_file_rounded,
                busy: _busy,
                onPressed: widget.session.ready ? _choose : null,
              )
            else
              const HelperText(_androidOnly),
            if (_error case final error?)
              HelperText(error, color: Theme.of(context).colorScheme.error),
          ],
        ),
      ),
    );
  }
}

const _androidOnly = 'Watching your own file works on Android phones for now.';

/// This phone's copy of the room's video, with the controls below it.
///
/// Create one per media id: a new video is a new copy to open.
class FileStage extends StatefulWidget {
  const FileStage({
    super.key,
    required this.session,
    required this.mediaId,
    required this.playerHeight,
    this.typing = false,
    this.tight = false,
  });
  final PartySession session;
  final String mediaId;
  final double playerHeight;

  /// Nothing fits below the controls: notices take their room from the
  /// picture instead, so they are seen without scrolling.
  final bool tight;

  /// The keyboard is up: keep the picture, give up everything below it.
  final bool typing;

  @override
  State<FileStage> createState() => _FileStageState();
}

class _FileStageState extends State<FileStage> {
  PartySession get session => widget.session;
  FilePlayer? _player;
  FileSync? _sync;
  bool _busy = false;
  bool _started = false;
  String? _error;

  /// Members who said their copy is open.
  final _opened = <String>{};
  Set<String> _present = const {};
  bool _wasReady = false;
  StreamSubscription<ServerMessage>? _messages;
  Timer? _announce;
  DateTime _lastAnnounced = DateTime.fromMillisecondsSinceEpoch(0);

  Route<void>? _fullscreen;
  NavigatorState? _navigator;

  @override
  void initState() {
    super.initState();
    _present = {for (final m in session.members) m.id};
    _wasReady = session.ready;
    session.addListener(_onSession);
    _messages = session.client.messages.listen((message) {
      if (message is PositionReport &&
          mounted &&
          session.state.mediaId == widget.mediaId &&
          _opened.add(message.from)) {
        setState(() {});
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final known = OpenedVideos.of(widget.mediaId);
    if (known != null) unawaited(_open(known));
  }

  void _onSession() {
    final present = {for (final m in session.members) m.id};
    _opened.removeWhere((id) => !present.contains(id));
    // Someone who just arrived, or a new connection, hasn't heard from us.
    final news =
        present.difference(_present).isNotEmpty ||
        (session.ready && !_wasReady);
    _present = present;
    _wasReady = session.ready;
    if (news) _sayOpened();
    if (mounted) setState(() {});
  }

  /// Tell the room this copy is open. Several arrivals share one message.
  void _sayOpened() {
    if (_sync == null || _announce != null) return;
    const gap = Duration(seconds: 4);
    final since = DateTime.now().difference(_lastAnnounced);
    final wait = since >= gap ? const Duration(milliseconds: 300) : gap - since;
    _announce = Timer(wait, () {
      _announce = null;
      final sync = _sync;
      if (!mounted || sync == null || !session.ready) return;
      _lastAnnounced = DateTime.now();
      session.reportPosition(sync.roomPosition);
    });
  }

  Future<void> _open(LocalVideo video) async {
    final player = FileAccessScope.of(context).player(video.uri);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await player.open();
    } on FilePlayerException catch (e) {
      await player.close();
      OpenedVideos.forget(widget.mediaId);
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
      return;
    }
    if (!mounted) return unawaited(player.close());
    final before = (_sync, _player);
    setState(() {
      _busy = false;
      _player = player;
      _sync = FileSync(session, player);
    });
    before.$1?.dispose();
    unawaited(before.$2?.close());
    _sayOpened();
  }

  /// Open this phone's copy of what the room is already watching.
  Future<void> _chooseCopy() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final video = await FileAccessScope.of(context).choose();
      if (!mounted) return;
      if (video != null) {
        OpenedVideos.remember(widget.mediaId, video);
        _leaveFullscreen();
        await _open(video);
      }
    } on FilePlayerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Host only: put on another video for everyone.
  Future<void> _change() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await chooseRoomVideo(context, session);
    } on FilePlayerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  double get _length =>
      _sync?.length ?? (fileLength(widget.mediaId)?.inMilliseconds ?? 0) / 1000;

  void _toggle() {
    final sync = _sync;
    if (sync != null) return unawaited(sync.toggle());
    // The host can still run the room before opening a copy.
    if (!session.ready || !session.isHost) return;
    final at = session.state.expectedPosition(session.serverNow());
    if (session.state.playing) return session.pause(at.clamp(0, _length));
    session.play(at >= _length - 0.5 ? 0 : at);
  }

  void _seek(double seconds) {
    final sync = _sync;
    if (sync != null) return sync.seek(seconds);
    if (session.ready && session.isHost) session.seek(seconds);
  }

  void _enterFullscreen() {
    final sync = _sync;
    if (sync == null || _fullscreen != null) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => _FullscreenFile(
        session: session,
        sync: sync,
        length: _length,
        onToggle: _toggle,
        onSeek: _seek,
      ),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    );
    _navigator = navigator;
    _fullscreen = route;
    unawaited(
      navigator.push(route).whenComplete(() {
        if (identical(_fullscreen, route)) _fullscreen = null;
      }),
    );
  }

  void _leaveFullscreen() {
    final route = _fullscreen;
    _fullscreen = null;
    if (route != null && route.isActive) _navigator?.removeRoute(route);
  }

  @override
  void dispose() {
    session.removeListener(_onSession);
    unawaited(_messages?.cancel());
    _announce?.cancel();
    _sync?.dispose();
    final player = _player;
    // The full-screen page is another route: it can't go during this build,
    // and it shows the picture until it does.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _leaveFullscreen();
      unawaited(player?.close());
    });
    super.dispose();
  }

  List<Widget> _notices() {
    final sync = _sync;
    final player = _player;
    if (sync == null || player == null) return const [];
    final host = fileLength(widget.mediaId)!.inMilliseconds / 1000;
    final gap = sync.length - host;
    final waiting = [
      for (final m in session.members)
        if (m.id != session.me?.id && !_opened.contains(m.id)) m.name,
    ];
    final scheme = Theme.of(context).colorScheme;
    return [
      if (_error case final error?)
        NoticeStrip(
          icon: Icons.error_outline_rounded,
          text: error,
          color: scheme.error,
        ),
      if (player.failed)
        NoticeStrip(
          icon: Icons.error_outline_rounded,
          text: 'The video stopped on this phone',
          action: TextButton(
            onPressed: _busy
                ? null
                : () {
                    final video = OpenedVideos.of(widget.mediaId);
                    unawaited(video == null ? _chooseCopy() : _open(video));
                  },
            child: const Text('Open again'),
          ),
        )
      else if (player.silent)
        const NoticeStrip(
          icon: Icons.volume_off_rounded,
          text:
              'This phone can’t play this file’s sound. '
              'A copy with AAC sound will work.',
        ),
      if (gap.abs() > 2)
        NoticeStrip(
          icon: Icons.content_cut_rounded,
          text:
              'Your copy is ${_span(gap.abs())} '
              '${gap > 0 ? 'longer' : 'shorter'} than the host’s, '
              'so scenes may not line up',
        ),
      if (!session.state.playing && session.members.length > 1)
        if (waiting.isEmpty)
          NoticeStrip(
            icon: Icons.check_circle_outline_rounded,
            text: session.isHost
                ? 'Everyone’s copy is open. Press play when you’re ready.'
                : 'Everyone’s copy is open',
            color: scheme.secondary,
          )
        else
          NoticeStrip(
            icon: Icons.hourglass_top_rounded,
            text: waiting.length == 1
                ? 'Waiting for ${waiting.single} to open their copy'
                : 'Waiting for ${waiting.length} people to open their copies',
          ),
    ];
  }

  static String _span(double seconds) {
    final total = seconds.round();
    if (total < 60) return '$total seconds';
    final minutes = (total / 60).round();
    return minutes == 1 ? '1 minute' : '$minutes minutes';
  }

  Widget _controls() => FileControls(
    session: session,
    sync: _sync,
    length: _length,
    onToggle: _toggle,
    onSeek: _seek,
    trailing: [
      IconButton(
        tooltip: session.isHost
            ? 'Choose another video for everyone'
            : 'Open a different copy',
        onPressed: _busy || !FileAccessScope.of(context).picker.supported
            ? null
            : session.isHost
            ? _change
            : _chooseCopy,
        icon: const Icon(Icons.video_file_outlined),
      ),
      if (_sync != null)
        IconButton(
          tooltip: 'Full screen',
          onPressed: _enterFullscreen,
          icon: const Icon(Icons.fullscreen_rounded),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final player = _player;
    if (player == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.typing)
            _OpenCard(
              title: session.state.mediaTitle ?? 'A video',
              length: fileLength(widget.mediaId)!,
              busy: _busy,
              error: _error,
              onChoose: FileAccessScope.of(context).picker.supported
                  ? _chooseCopy
                  : null,
            ),
          if (!widget.typing && session.isHost) _controls(),
        ],
      );
    }
    final notices = widget.typing ? const <Widget>[] : _notices();
    return KeepAwake(
      enabled: session.state.playing,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: widget.playerHeight,
            width: double.infinity,
            child: Column(
              children: [
                Expanded(
                  child: _Picture(player: player, onTap: _enterFullscreen),
                ),
                if (widget.tight)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: widget.playerHeight / 2,
                    ),
                    child: SingleChildScrollView(
                      primary: false,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: notices,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (!widget.typing) _controls(),
          if (!widget.tight) ...notices,
        ],
      ),
    );
  }
}

class _Picture extends StatelessWidget {
  const _Picture({required this.player, this.onTap});
  final FilePlayer player;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black,
    child: Semantics(
      image: true,
      label: 'Your copy of the video',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: onTap,
        child: Center(
          child: AspectRatio(
            aspectRatio: player.aspectRatio,
            child: player.picture(),
          ),
        ),
      ),
    ),
  );
}

/// What the room is watching, and the way to open it here.
class _OpenCard extends StatelessWidget {
  const _OpenCard({
    required this.title,
    required this.length,
    required this.busy,
    required this.error,
    required this.onChoose,
  });
  final String title;
  final Duration length;
  final bool busy;
  final String? error;
  final VoidCallback? onChoose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: GlassCard(
          radius: 28,
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const ExcludeSemantics(
                    child: AppBadge(StreamingApp.file, size: 48),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(
                          formatClock(length.inMilliseconds / 1000),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                onChoose == null
                    ? _androidOnly
                    : 'Open your own copy of this video. It stays on your '
                          'phone, and Yapcorn keeps everyone at the same '
                          'moment.',
                style: theme.textTheme.bodyMedium?.copyWith(color: muted),
              ),
              if (error case final error?)
                Semantics(
                  liveRegion: true,
                  child: HelperText(error, color: theme.colorScheme.error),
                ),
              if (onChoose != null) ...[
                const SizedBox(height: 16),
                PrimaryPill(
                  label: 'Open your copy',
                  icon: Icons.folder_open_rounded,
                  busy: busy,
                  onPressed: onChoose,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Play, timeline and clock. Guests see the same line without the handles.
class FileControls extends StatefulWidget {
  const FileControls({
    super.key,
    required this.session,
    required this.sync,
    required this.length,
    required this.onToggle,
    required this.onSeek,
    this.trailing = const [],
  });
  final PartySession session;
  final FileSync? sync;
  final double length;
  final VoidCallback onToggle;
  final ValueChanged<double> onSeek;
  final List<Widget> trailing;

  @override
  State<FileControls> createState() => _FileControlsState();
}

class _FileControlsState extends State<FileControls> {
  Timer? _clock;
  double? _dragging;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (widget.session.state.playing) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.session, widget.sync]),
    builder: (context, _) {
      final session = widget.session;
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final host = session.isHost && session.ready;
      final length = widget.length <= 0 ? 1.0 : widget.length;
      final room = session.clockReady || !session.state.playing
          ? session.state.expectedPosition(session.serverNow())
          : session.state.position;
      final at = (_dragging ?? room).clamp(0.0, length).toDouble();
      final drift = widget.sync?.drift;
      final (String?, Color) status = !session.state.playing || drift == null
          ? (null, scheme.onSurfaceVariant)
          : drift.abs() < .25
          ? ('In sync', scheme.secondary)
          : ('Catching up', scheme.tertiary);
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (session.isHost)
              SizedBox(
                height: 40,
                child: Slider(
                  value: at,
                  max: length,
                  label: formatClock(at),
                  semanticFormatterCallback: formatClock,
                  onChangeStart: host ? (v) => _dragging = v : null,
                  onChanged: host ? (v) => setState(() => _dragging = v) : null,
                  onChangeEnd: host
                      ? (v) {
                          widget.onSeek(v);
                          setState(() => _dragging = null);
                        }
                      : null,
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: ExcludeSemantics(
                  child: LinearProgressIndicator(
                    value: at / length,
                    minHeight: 4,
                    borderRadius: Glass.pill,
                    backgroundColor: scheme.surfaceContainerHigh,
                  ),
                ),
              ),
            Row(
              children: [
                if (session.isHost)
                  IconButton.filled(
                    tooltip: session.state.playing
                        ? 'Pause for everyone'
                        : 'Play for everyone',
                    onPressed: host ? widget.onToggle : null,
                    icon: Icon(
                      session.state.playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text.rich(
                      TextSpan(
                        text: '${formatClock(at)} / ${formatClock(length)}',
                        children: [
                          if (status.$1 case final label?)
                            TextSpan(
                              text: ' · $label',
                              style: TextStyle(color: status.$2),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                ...widget.trailing,
              ],
            ),
          ],
        ),
      );
    },
  );
}

/// The picture alone, sideways for a wide film. Tap for the controls.
class _FullscreenFile extends StatefulWidget {
  const _FullscreenFile({
    required this.session,
    required this.sync,
    required this.length,
    required this.onToggle,
    required this.onSeek,
  });
  final PartySession session;
  final FileSync sync;
  final double length;
  final VoidCallback onToggle;
  final ValueChanged<double> onSeek;

  @override
  State<_FullscreenFile> createState() => _FullscreenFileState();
}

class _FullscreenFileState extends State<_FullscreenFile> {
  bool _controls = true;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
    if (widget.sync.player.aspectRatio > 1) {
      unawaited(
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
      );
    }
    _hideSoon();
  }

  @override
  void dispose() {
    _hide?.cancel();
    unawaited(SystemChrome.setPreferredOrientations(const []));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    super.dispose();
  }

  void _hideSoon() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      // Paused, or read aloud, the controls stay.
      if (!mounted || MediaQuery.accessibleNavigationOf(context)) return;
      if (widget.session.state.playing) setState(() => _controls = false);
    });
  }

  void _tap() {
    setState(() => _controls = !_controls);
    if (_controls) _hideSoon();
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: SyncRoom.dark(),
    child: Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _Picture(player: widget.sync.player, onTap: _tap),
          ReactionOverlay(reactions: widget.session.reactions, maxVisible: 5),
          if (_controls)
            Align(
              alignment: Alignment.bottomCenter,
              child: Listener(
                onPointerDown: (_) => _hideSoon(),
                child: DecoratedBox(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black87],
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    child: FileControls(
                      session: widget.session,
                      sync: widget.sync,
                      length: widget.length,
                      onToggle: widget.onToggle,
                      onSeek: widget.onSeek,
                      trailing: [
                        IconButton(
                          tooltip: 'Leave full screen',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.fullscreen_exit_rounded),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
