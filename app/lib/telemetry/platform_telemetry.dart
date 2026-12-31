import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../build_config.dart';
import 'sentry_diagnostics.dart';
import 'telemetry.dart';

bool supportsTelemetry({
  required TargetPlatform platform,
  required bool web,
  required bool release,
  required bool emulator,
}) => release && !web && platform == TargetPlatform.android && !emulator;

String eventName(RoomOperation op) => switch (op) {
  RoomOperation.create => 'room_create_attempt',
  RoomOperation.lookup => 'room_lookup_attempt',
};
String traceName(RoomOperation op) => switch (op) {
  RoomOperation.create => 'room_create',
  RoomOperation.lookup => 'room_lookup',
};

Telemetry platformTelemetry() {
  // v2: diagnostics moved from Firebase to Sentry, so ask again.
  const key = 'optional_sharing_v2';
  const pending = 'optional_sharing_withdrawal_pending_v1';
  final prefs = SharedPreferencesAsync();
  return Telemetry(
    backend: _Backend(),
    diagnosticsAvailable: sentryDsn.isNotEmpty,
    read: () => prefs.getInt(key),
    write: (bits) => bits == 0 ? prefs.remove(key) : prefs.setInt(key, bits),
    withdrawalPending: () async => await prefs.getBool(pending) ?? false,
    setWithdrawalPending: (value) =>
        value ? prefs.setBool(pending, true) : prefs.remove(pending),
  );
}

/// Firebase counts usage. Sentry takes crash reports and timings.
class _Backend implements TelemetryBackend {
  static const _sentry = SentryDiagnostics();

  @override
  Future<void> analytics(bool enabled) async {
    final sdk = FirebaseAnalytics.instance;
    final consent = sdk.setConsent(
      analyticsStorageConsentGranted: enabled,
      adStorageConsentGranted: false,
      adUserDataConsentGranted: false,
      adPersonalizationSignalsConsentGranted: false,
    );
    if (!enabled) {
      await Future.wait([consent, sdk.setAnalyticsCollectionEnabled(false)]);
      return;
    }
    await consent;
    await sdk.setAnalyticsCollectionEnabled(true);
  }

  @override
  Future<void> diagnostics(bool enabled, {required bool purge}) async {
    // Stopping always discards what has not been sent.
    if (!enabled || purge) await _sentry.stop();
    if (enabled) await _sentry.start();
  }

  @override
  Future<void> event(RoomOperation op) =>
      FirebaseAnalytics.instance.logEvent(name: eventName(op));

  @override
  Future<StopTrace> start(RoomOperation op) async =>
      _sentry.trace(traceName(op));
}
