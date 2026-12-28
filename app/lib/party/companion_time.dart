import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../apps/companion.dart';
import '../prefs/app_prefs.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'account_room_guard.dart';
import 'party_session.dart';

// Keep this aligned with MAX_REPORT_POS in server/src/protocol.ts.
const maxCompanionSeconds = 48 * 3600;

/// Shared start times require complete mm:ss or h:mm:ss fields.
double? parseCompanionStartTime(String input) => _seconds(
  RegExp(r'^(?:(\d{1,2}):)?(\d{2}):(\d{2})$').firstMatch(input.trim()),
)?.toDouble();

/// Local elapsed time also accepts m:ss and compact digits on numeric keyboards.
int? parseCompanionTime(String input) {
  final text = input.trim();
  if (text.length > 8) return null;
  final parts =
      RegExp(r'^(?:(\d{1,2}):)?(\d{1,2}):(\d{2})$').firstMatch(text) ??
      RegExp(r'^(\d{1,2})?(\d{2})(\d{2})$').firstMatch(text);
  if (parts != null && parts[1] != null && parts[2]!.length != 2) return null;
  return _seconds(parts);
}

int? _seconds(RegExpMatch? parts) {
  if (parts == null) return null;
  final hours = int.parse(parts[1] ?? '0');
  final minutes = int.parse(parts[2]!);
  final seconds = int.parse(parts[3]!);
  if (minutes >= 60 || seconds >= 60) return null;
  final total = hours * 3600 + minutes * 60 + seconds;
  return total <= maxCompanionSeconds ? total : null;
}

Future<void> showCompanionStartTime(
  BuildContext context,
  PartySession session,
) => _showTimeSheet(context, session, edit: true);

Future<void> showCompanionCatchUp(BuildContext context, PartySession session) =>
    _showTimeSheet(context, session, edit: false);

Future<void> _showTimeSheet(
  BuildContext context,
  PartySession session, {
  required bool edit,
}) async {
  final initial = session.state;
  final service = CompanionApp.forMediaId(initial.mediaId);
  if (!session.ready || service == null || (edit && !session.isHost)) return;
  final prefs = PrefsScope.of(context);
  final host = session.hostId;
  final generation = prefs.accountGeneration;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (_) => AccountRoomGuard(
      prefs: prefs,
      generation: generation,
      builder: (_, current) => _TimeSheet(
        session: session,
        service: service.name,
        initial: initial,
        host: host,
        edit: edit,
        current: current,
      ),
    ),
  );
}

class _TimeSheet extends StatefulWidget {
  const _TimeSheet({
    required this.session,
    required this.service,
    required this.initial,
    required this.host,
    required this.edit,
    required this.current,
  });

  final PartySession session;
  final String service;
  final PlaybackState initial;
  final String? host;
  final bool edit;
  final bool Function() current;

  @override
  State<_TimeSheet> createState() => _TimeSheetState();
}

class _TimeSheetState extends State<_TimeSheet> with WidgetsBindingObserver {
  PartySession get room => widget.session;
  bool _changed = false;
  Timer? _timer;

  // Editing never changes the shared clock until the server responds.
  final _input = TextEditingController();
  String? _error;
  double? _pending;
  int? _sentVersion;

  // A private target stays fixed. Only the time left to reach it ticks.
  late PlaybackState _timeline = widget.initial;
  double? _target;
  int? _deadline;
  bool _expired = false;

  bool get _sameRoom =>
      !_changed &&
      room.hostId == widget.host &&
      room.state.mediaId == widget.initial.mediaId &&
      room.state.mediaTitle == widget.initial.mediaTitle &&
      (!widget.edit || room.isHost);

  bool get _canAct =>
      mounted &&
      widget.current() &&
      _sameRoom &&
      room.ready &&
      ModalRoute.of(context)?.isCurrent == true;

  bool get _timed => !room.state.playing || room.clockReady;

  @override
  void initState() {
    super.initState();
    room.addListener(_update);
    if (widget.edit) {
      if (_timed) {
        _input.text = formatClock(
          widget.initial.expectedPosition(room.serverNow()),
        );
      }
    } else {
      WidgetsBinding.instance.addObserver(this);
      _prepare();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    room.removeListener(_update);
    _timer?.cancel();
    _input.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Even a short trip out of SyncRoom may have hidden the play cue.
    setState(_expire);
  }

  void _update() {
    if (!mounted || !widget.current()) return;
    if (!_sameRoom) _changed = true;
    if (widget.edit) {
      if (_changed || !room.ready) {
        _clearPending();
      } else if (_pending != null &&
          room.state.version > _sentVersion! &&
          !room.state.playing &&
          room.state.position == _pending) {
        _clearPending();
        if (_canAct) Navigator.of(context).pop();
        return;
      }
    } else if (_changed ||
        !room.ready ||
        (_target != null && !_timed) ||
        _timeline.playing != room.state.playing ||
        !sameCompanionPosition(_timeline, room.state, room.serverNow())) {
      _expire();
    } else if (_target == null && !_expired) {
      _prepare();
    }
    setState(() {});
  }

  void _clearPending() {
    _timer?.cancel();
    _pending = null;
  }

  void _save(PlaybackState snapshot) {
    if (!_canAct || _pending != null || !identical(snapshot, room.state)) {
      return;
    }
    final time = parseCompanionStartTime(_input.text);
    if (time == null) {
      setState(() => _error = 'Enter mm:ss or h:mm:ss up to 48:00:00.');
      return;
    }
    _pending = time;
    _sentVersion = room.state.version;
    _error = null;
    _timer = Timer(const Duration(seconds: 8), () {
      setState(() {
        _pending = null;
        _error = 'Time unconfirmed. Check the room and try again.';
      });
    });
    room.pause(time);
    if (!room.ready) _clearPending();
    setState(() {});
  }

  void _expire() {
    _timer?.cancel();
    _target = null;
    _deadline = null;
    _expired = true;
  }

  void _prepare() {
    if (!_sameRoom || !room.ready || !_timed) return;
    _timer?.cancel();
    _expired = false;
    _timeline = room.state;
    final state = _timeline;
    if (!state.playing) {
      _target = state.position;
      return;
    }
    final deadline = room.serverNow() + 15000;
    _deadline = deadline;
    _target = state.expectedPosition(deadline);
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      setState(() {
        if (!room.ready ||
            !room.clockReady ||
            room.serverNow() >= deadline + 1000) {
          _expire();
        }
      });
    });
  }

  List<Widget> _editor(BuildContext context, PlaybackState snapshot) => [
    Text('Set starting time', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: SyncRoom.gutterSm),
    Text('This pauses the room clock. Set ${widget.service} to the same time.'),
    const SizedBox(height: SyncRoom.gutterLg),
    GlassField(
      controller: _input,
      label: 'Starting time',
      hint: 'mm:ss or h:mm:ss',
      textInputAction: TextInputAction.done,
      enabled: _pending == null,
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => _save(snapshot),
    ),
    if (_error != null)
      Semantics(
        liveRegion: true,
        child: HelperText(_error!, color: Theme.of(context).colorScheme.error),
      )
    else if (!room.ready)
      const HelperText('Reconnecting. Your edit is still here.'),
    const SizedBox(height: SyncRoom.gutterLg),
    PrimaryPill(
      label: _pending == null ? 'Set time' : 'Waiting for room…',
      onPressed: room.ready && _pending == null ? () => _save(snapshot) : null,
    ),
  ];

  List<Widget> _catchUp(BuildContext context) {
    final theme = Theme.of(context);
    final deadline = _deadline;
    final remaining = deadline == null ? null : deadline - room.serverNow();
    final seconds = remaining == null ? 0 : (remaining / 1000).ceil();
    final target = _target;
    final available = room.ready && _timed;
    final missed = _expired || (remaining != null && remaining <= -1000);
    return [
      Text(
        'Catch up privately',
        textAlign: TextAlign.center,
        style: theme.textTheme.titleLarge,
      ),
      const SizedBox(height: SyncRoom.gutterMd),
      if (!available)
        const Text('Waiting for the room clock…', textAlign: TextAlign.center)
      else if (missed || target == null) ...[
        const Text('This target has expired.', textAlign: TextAlign.center),
        const SizedBox(height: SyncRoom.gutterMd),
        PrimaryPill(
          label: 'New target',
          onPressed: () {
            if (_canAct && _timed) setState(_prepare);
          },
        ),
      ] else ...[
        Text(
          'Seek to this time in ${widget.service}',
          textAlign: TextAlign.center,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: SyncRoom.gutterSm),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              formatClock(target),
              style: SyncRoom.monoSmall(theme.colorScheme.secondary)
                  .copyWith(fontSize: 32),
            ),
          ),
        ),
        Semantics(
          liveRegion: remaining == null || seconds <= 0,
          child: Text(
            remaining == null
                ? 'Stay paused until the host starts the room clock.'
                : seconds <= 0
                ? 'Press play now'
                : 'Press play in $seconds ${seconds == 1 ? 'second' : 'seconds'}',
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: SyncRoom.gutterMd),
        const Text(
          'Only you see this. The room clock stays the same.',
          textAlign: TextAlign.center,
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        SyncRoom.pageMargin,
        SyncRoom.gutterXl,
        SyncRoom.pageMargin,
        MediaQuery.viewInsetsOf(context).bottom + SyncRoom.gutterSm,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_sameRoom)
            const Text(
              'The host or title changed. Return to the room to continue.',
            )
          else if (widget.edit)
            ..._editor(context, room.state)
          else
            ..._catchUp(context),
          const SizedBox(height: SyncRoom.gutterSm),
          TextButton(
            onPressed: () {
              if (ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).pop();
              }
            },
            child: const Text('Close'),
          ),
        ],
      ),
    ),
  );
}
