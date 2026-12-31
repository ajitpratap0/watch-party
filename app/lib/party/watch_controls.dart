import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../prefs/app_prefs.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'party_session.dart';

String watchStatus(PartySession session) {
  if (!session.clockReady) return appText.readinessChecking;
  final signals = session.watchReadiness;
  final people = session.members;
  final count = people.where((m) => signals[m.id] == 'ready').length;
  final waiting = people.where((m) => signals[m.id] == 'wait').length;
  if (count == 2 && people.length == 2) return appText.readinessBoth;
  return waiting == 0
      ? appText.readinessCount(count, people.length)
      : appText.readinessCountWaiting(count, people.length, waiting);
}

/// Translate the server deadline to this device's local wall clock.
String watchDeadline(PartySession session) {
  final local = DateTime.fromMillisecondsSinceEpoch(
    ((session.state.refTime - session.client.clock.offsetMs) / 1000).round() *
        1000,
  );
  return [
    local.hour,
    local.minute,
    local.second,
  ].map((part) => part.toString().padLeft(2, '0')).join(':');
}

/// Keyed to one viewer, host and timeline. Recheck captured context in case
/// the room changed between a gesture and the next frame.
class WatchControls extends StatefulWidget {
  const WatchControls({
    required super.key,
    required this.session,
    required this.position,
    required this.readPosition,
    required this.canAct,
    required this.beginControl,
    required this.manual,
    required this.delay,
    required this.onDelay,
  });

  final PartySession session;
  final double position;
  final double Function() readPosition;
  final bool Function() canAct;
  final bool Function() beginControl;
  final bool manual;

  /// Countdown length. The panel holds it, because a new time is a new key.
  final int delay;
  final ValueChanged<int> onDelay;

  @override
  State<WatchControls> createState() => _WatchControlsState();
}

class _WatchControlsState extends State<WatchControls> {
  Set<String>? _confirm;
  Timer? _retry;
  (String?, String?)? _pending;

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final state = session.state;
    final host = session.hostId;
    final me = session.me?.id;
    final isHost = session.isHost;
    final prefs = PrefsScope.of(context);
    final generation = prefs.accountGeneration;
    final scheme = Theme.of(context).colorScheme;

    bool current() =>
        mounted &&
        prefs.roomsAllowed &&
        prefs.accountGeneration == generation &&
        session.watchTogether &&
        session.isCurrent?.call() != false &&
        session.hostId == host &&
        session.me?.id == me &&
        identical(session.state, state) &&
        widget.canAct() &&
        ModalRoute.of(context)?.isCurrent == true;

    Set<String> waiting() {
      final signals = session.watchReadiness;
      return {
        for (final m in session.members)
          if (signals[m.id] == 'wait') m.id,
      };
    }

    PauseRequest? request() =>
        session.pauseRequests.where((r) => isHost || r.from == me).firstOrNull;

    (String?, String?) snapshot() =>
        (session.watchReadiness[me], request()?.id);

    final observed = snapshot();
    if (_pending != observed) _pending = null;
    final enabled = widget.canAct() && _pending == null;

    // Keep the last confirmed signal visible, including on failed writes.
    void signal(VoidCallback send) {
      if (!current() || _pending != null || observed != snapshot()) return;
      setState(() => _pending = observed);
      _retry?.cancel();
      _retry = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _pending = null);
      });
      send();
    }

    Widget primary(String label, VoidCallback? action, {IconData? icon}) =>
        PrimaryPill(
          label: label,
          icon: icon,
          onPressed: enabled ? action : null,
        );

    Widget tonal(String label, VoidCallback action) => FilledButton.tonalIcon(
      onPressed: enabled ? action : null,
      icon: const Icon(Icons.pause_rounded, size: 20),
      label: Text(label, textAlign: TextAlign.center),
    );

    Widget secondary(String label, VoidCallback action) => TextButton(
      onPressed: enabled ? action : null,
      child: Text(label, textAlign: TextAlign.center),
    );

    Widget actions(List<Widget> children) => Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: children,
    );

    Widget message(String label) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Semantics(
        liveRegion: true,
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(color: scheme.secondary),
        ),
      ),
    );

    final mine = observed.$1;
    final active = request();
    if (state.playing && !isHost) {
      if (!session.members.any((m) => m.id == host)) {
        return message(context.text.readinessWaitingForAHost);
      }
      return active == null
          ? secondary(
              context.text.readinessAskToPause,
              () => signal(session.askToPause),
            )
          : Column(
              children: [
                message(context.text.readinessPauseRequestedKeepWatchingFor),
                secondary(
                  context.text.readinessWithdrawRequest,
                  () => signal(session.withdrawPause),
                ),
              ],
            );
    }

    if (state.playing && active != null) {
      final name = session.members
          .where((m) => m.id == active.from)
          .firstOrNull
          ?.name;
      void resolve(bool accept) {
        signal(() {
          if (!accept || widget.beginControl()) {
            session.resolvePause(active.id, accept: accept);
          }
        });
      }

      return Column(
        children: [
          message(
            context.text.readinessNameAskedToPause(
              name ?? context.text.readinessAGuest,
            ),
          ),
          actions([
            primary(context.text.commonPauseForEveryone, () => resolve(true)),
            secondary(context.text.readinessKeepGoing, () => resolve(false)),
          ]),
        ],
      );
    }

    void pause() {
      if (current() && widget.beginControl()) {
        session.pauseWatch();
      }
    }

    if (state.playing && !widget.manual) {
      return tonal(context.text.commonPauseForEveryone, pause);
    }

    final waiters = waiting();
    if (!setEquals(_confirm, waiters)) _confirm = null;
    final confirmation = _confirm;
    final delay = widget.delay;
    final position = widget.position;
    // An already running clock can advance beyond the manual input limit.
    // It can still be paused at any time using the server's current position.
    final canStart = position >= 0 && position <= maxReportPosition;
    void start() {
      if (!canStart ||
          !current() ||
          _pending != null ||
          delay != widget.delay ||
          !identical(confirmation, _confirm) ||
          (!state.playing && position != widget.position)) {
        return;
      }
      // A playing clock can cross a second or the 48-hour limit between
      // the last visible tick and this tap, including after confirmation.
      final live = widget.readPosition();
      if (!live.isFinite || live < 0 || live > maxReportPosition) return;
      final latest = waiting();
      if (latest.isNotEmpty && !setEquals(confirmation, latest)) {
        setState(() => _confirm = latest);
      } else if (widget.beginControl()) {
        setState(() => _confirm = null);
        session.startWatchCountdown(live, delay);
      }
    }

    if (confirmation != null && canStart) {
      final who = session.members.firstWhere(
        (m) => confirmation.contains(m.id),
      );
      final warning = confirmation.length == 1
          ? who.id == me
                ? context.text.startAnywayYou
                : context.text.startAnywayPerson(who.name)
          : context.text.startAnywayMany(confirmation.length);
      return Column(
        children: [
          message(warning),
          actions([
            secondary(
              context.text.readinessWait,
              () => setState(() => _confirm = null),
            ),
            primary(context.text.readinessStartAnyway, start),
          ]),
        ],
      );
    }

    Widget option(int ms, String label) => ChoiceChip(
      label: Text(label),
      selected: delay == ms,
      onSelected: !enabled
          ? null
          : (_) {
              if (current()) widget.onDelay(ms);
            },
    );

    final readyLabel = context.text.readinessImReadyAtPosition(
      formatClock(state.position),
    );
    final signals = session.watchReadiness;
    void ready() => signal(() => session.setReadiness('ready'));
    void wait() => signal(() => session.setReadiness('wait'));
    void clear() => signal(() => session.setReadiness('clear'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isHost) ...[
          if (state.playing) ...[
            tonal(context.text.commonPauseForEveryone, pause),
            const SizedBox(height: 8),
          ],
          actions([
            option(countdownMs, '3.5s'),
            option(longCountdownMs, context.text.readiness15sToSwitch),
          ]),
          const SizedBox(height: 8),
          primary(
            widget.manual
                ? context.text.readinessStartFromPosition(formatClock(position))
                : context.text.readinessStartCountdown,
            canStart ? start : null,
            icon: Icons.timer_outlined,
          ),
          if (!canStart)
            message(
              widget.manual
                  ? context.text.readinessAdjustYourTimeTo48
                  : context.text.readinessTapTheRoomClockAnd,
            ),
        ],
        if (!state.playing) ...[
          if (mine == 'ready' &&
              session.members.any((m) => signals[m.id] != 'ready'))
            message(
              context.text.readinessYoureReadyAtPosition(
                formatClock(state.position),
              ),
            )
          else if (mine == 'wait')
            message(context.text.readinessYouAskedForMoreTime),
          if (!isHost && mine != 'ready') primary(readyLabel, ready),
          actions([
            if (isHost && mine != 'ready') secondary(readyLabel, ready),
            if (mine != 'wait')
              secondary(context.text.readinessINeedAMinute, wait),
            if (mine != null)
              secondary(context.text.readinessClearCheckIn, clear),
          ]),
        ],
      ],
    );
  }
}
