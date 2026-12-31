import 'dart:async';

import 'package:flutter/widgets.dart';

/// No URLs, room details, exception objects or arbitrary event parameters cross
/// this boundary. The two choices belong to this installation, not an account.
enum RoomOperation { create, lookup }

typedef StopTrace = Future<void> Function();

abstract interface class TelemetryBackend {
  Future<void> analytics(bool enabled);
  Future<void> diagnostics(bool enabled, {required bool purge});
  Future<void> event(RoomOperation op);
  Future<StopTrace> start(RoomOperation op);
}

class Telemetry extends ChangeNotifier {
  Telemetry({
    required this._backend,
    required this._read,
    required this._write,
    required this._withdrawalPending,
    required this._setWithdrawalPending,
    this.diagnosticsAvailable = true,
  });

  final TelemetryBackend _backend;
  final Future<int?> Function() _read;
  final Future<void> Function(int) _write;
  final Future<bool> Function() _withdrawalPending;
  final Future<void> Function(bool) _setWithdrawalPending;

  /// False in a build without a reporting address: no choice to offer then.
  final bool diagnosticsAvailable;
  static const _usage = 1;
  static const _diagnostic = 2;
  int _choices = 0;
  final _traces = <Future<StopTrace>>{};
  final _stopping = <Future<void>>{};
  bool _needsRetry = false;
  bool get needsRetry => _needsRetry;
  bool _busy = false;
  bool get analytics => _choices & _usage != 0;
  bool get diagnostics => _choices & _diagnostic != 0;

  Future<void> restore() async {
    if (_busy) return;
    _busy = true;
    try {
      // An interrupted withdrawal takes precedence over the previous grant.
      if (await _withdrawalPending()) {
        await _failClosed();
        return;
      }
      final saved = await _read() ?? 0;
      final choices = saved >= 0 && saved <= 3
          ? saved & (diagnosticsAvailable ? 3 : _usage)
          : 0;
      await _apply(choices, restoring: true);
    } catch (_) {
      await _failClosed();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<bool> change({
    required bool analytics,
    required bool diagnostics,
  }) async {
    if (_busy || (_needsRetry && (analytics || diagnostics))) return false;
    if (diagnostics && !diagnosticsAvailable) return false;
    _busy = true;
    final next = (analytics ? _usage : 0) | (diagnostics ? _diagnostic : 0);
    try {
      await _apply(next, restoring: false);
      return true;
    } catch (_) {
      await _failClosed();
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _apply(int next, {required bool restoring}) async {
    final before = _choices;
    final usage = next & _usage != 0;
    final diagnostic = next & _diagnostic != 0;
    // Switch off promptly even on slow storage. On a new grant, ask the
    // native SDK to discard old reports *before* persisting consent.
    _choices &= next;
    final withdrawing = !restoring && (_choices != before || _needsRetry);
    await Future.wait([
      if (withdrawing) _saveWithdrawal(_choices),
      if (!usage && (restoring || _needsRetry || before & _usage != 0))
        _backend.analytics(false),
      if (_needsRetry ||
          (restoring ? !diagnostic : (before ^ next) & _diagnostic != 0))
        _disableDiagnostics(),
    ]);
    if (!restoring && _choices != next) await _write(next);
    if (usage && (restoring || before & _usage == 0)) {
      await _backend.analytics(true);
    }
    if (diagnostic && (restoring || before & _diagnostic == 0)) {
      await _backend.diagnostics(true, purge: false);
    }
    if (withdrawing) await _setWithdrawalPending(false);
    _choices = next;
    _needsRetry = false;
  }

  Future<void> _saveWithdrawal(int choices) async {
    // Mark before updating the grant, in parallel with stopping collection.
    await _setWithdrawalPending(true);
    await _write(choices);
  }

  Future<void> _disableDiagnostics() async {
    await _backend.diagnostics(false, purge: true);
    // The native plugin retains handles until stop. Drain even a pending start
    // with collection disabled, before allowing any later grant.
    await Future.wait(_traces.toList().map(_finish));
    // A request may already have handed its stop to a native worker.
    await Future.wait(_stopping.toList());
  }

  Future<void> _failClosed() async {
    _choices = 0;
    // A broken adapter must not prevent the other adapter from switching off.
    try {
      await Future.wait([
        Future.sync(() => _setWithdrawalPending(true)),
        Future.sync(() => _write(0)),
        Future.sync(() => _backend.analytics(false)),
        _disableDiagnostics(),
      ]);
      await _setWithdrawalPending(false);
      _needsRetry = false;
    } catch (_) {
      _needsRetry = true;
    }
  }

  static Future<void> _ignore(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      // Optional diagnostics must not recursively report their own failures.
    }
  }

  /// Observe an attempt without delaying it, changing its error or retrying it.
  Future<T> observe<T>(RoomOperation op, Future<T> Function() action) async {
    if (analytics) unawaited(_ignore(() => _backend.event(op)));
    if (!diagnostics) return action();
    final trace = Future.sync(() => _backend.start(op));
    _traces.add(trace);
    trace.ignore();
    try {
      return await action();
    } finally {
      unawaited(_finish(trace, afterRequest: true));
    }
  }

  Future<void> _finish(
    Future<StopTrace> trace, {
    bool afterRequest = false,
  }) async {
    try {
      final stop = await trace;
      if (afterRequest && !diagnostics) return;
      if (!_traces.remove(trace)) return;
      final pending = _ignore(stop);
      _stopping.add(pending);
      await pending;
      _stopping.remove(pending);
    } catch (_) {
      _traces.remove(trace);
    }
  }
}

class TelemetryScope extends InheritedNotifier<Telemetry> {
  const TelemetryScope({
    super.key,
    required super.notifier,
    required super.child,
  });

  static Telemetry? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TelemetryScope>()?.notifier;
}
