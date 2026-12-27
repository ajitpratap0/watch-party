import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_performance/firebase_performance.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
String failureName(AppFailure failure) => switch (failure) {
  AppFailure.framework => 'flutter_framework',
  AppFailure.async => 'flutter_uncaught',
};

Telemetry firebaseTelemetry() {
  const key = 'optional_sharing_v1';
  const pending = 'optional_sharing_withdrawal_pending_v1';
  final prefs = SharedPreferencesAsync();
  return Telemetry(
    backend: _FirebaseBackend(),
    read: () => prefs.getInt(key),
    write: (bits) => bits == 0 ? prefs.remove(key) : prefs.setInt(key, bits),
    withdrawalPending: () async => await prefs.getBool(pending) ?? false,
    setWithdrawalPending: (value) =>
        value ? prefs.setBool(pending, true) : prefs.remove(pending),
  );
}

/// Forward the original error only to the existing local handlers. No details,
/// message, request or original stack are passed to the reporting callback.
void installErrorReporting(void Function(AppFailure) report) {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    report(AppFailure.framework);
    previous?.call(details);
  };
  final dispatcher = PlatformDispatcher.instance;
  final uncaught = dispatcher.onError;
  dispatcher.onError = (error, stack) {
    report(AppFailure.async);
    return uncaught?.call(error, stack) ?? false;
  };
}

class _FirebaseBackend implements TelemetryBackend {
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
    final crashes = FirebaseCrashlytics.instance;
    final performance = FirebasePerformance.instance;
    if (!enabled) {
      await Future.wait([
        crashes.setCrashlyticsCollectionEnabled(false),
        performance.setPerformanceCollectionEnabled(false),
      ]);
    }
    // Crashlytics may buffer failures locally while uploads are disabled.
    // Request a discard on first grant, never a retroactive send.
    if (purge) await crashes.deleteUnsentReports();
    if (enabled) {
      await performance.setPerformanceCollectionEnabled(true);
      await crashes.setCrashlyticsCollectionEnabled(true);
    }
  }

  @override
  Future<void> event(RoomOperation op) =>
      FirebaseAnalytics.instance.logEvent(name: eventName(op));

  @override
  Future<void> report(AppFailure failure) =>
      FirebaseCrashlytics.instance.recordError(
        failureName(failure),
        // Capture only the reporting site, never an exception's supplied stack.
        StackTrace.current,
        fatal: failure == AppFailure.async,
        printDetails: false,
      );

  @override
  Future<StopTrace> start(RoomOperation op) async {
    final trace = FirebasePerformance.instance.newTrace(traceName(op));
    await trace.start();
    return trace.stop;
  }
}
