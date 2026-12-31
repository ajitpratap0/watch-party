import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:watch_party/telemetry/platform_telemetry.dart';
import 'package:watch_party/telemetry/sentry_diagnostics.dart';
import 'package:watch_party/telemetry/telemetry.dart';

void main() {
  test('only Android releases without emulator auth offer sharing', () {
    for (final platform in TargetPlatform.values) {
      for (final web in [true, false]) {
        for (final release in [true, false]) {
          for (final emulator in [true, false]) {
            expect(
              supportsTelemetry(
                platform: platform,
                web: web,
                release: release,
                emulator: emulator,
              ),
              platform == TargetPlatform.android &&
                  !web &&
                  release &&
                  !emulator,
            );
          }
        }
      }
    }
  });
  test(
    'a crash report keeps the code location and drops everything private',
    () {
      const canary = 'private@example.invalid https://private.invalid/SECRET12';
      final report = SentryDiagnostics.scrub(
        SentryEvent(
          message: SentryMessage(canary),
          sdk: SdkVersion(name: 'sentry.dart', version: '1'),
          transaction: canary,
          serverName: canary,
          culprit: canary,
          logger: canary,
          user: SentryUser(id: canary, email: canary),
          request: SentryRequest(url: canary),
          tags: {'room': canary},
          breadcrumbs: [Breadcrumb(message: canary)],
          contexts: Contexts(
            device: SentryDevice(name: canary, model: 'Phone model'),
            app: SentryApp(name: canary, version: '1.2.3', viewNames: [canary]),
          )..['custom'] = canary,
          exceptions: [
            SentryException(
              type: 'FormatException',
              value: canary,
              mechanism: Mechanism(
                type: 'FlutterError',
                handled: false,
                description: canary,
                data: {'context': canary},
              ),
              stackTrace: SentryStackTrace(
                frames: [SentryStackFrame(function: 'PartySession.connect')],
              ),
            ),
          ],
        ),
      );
      final sent = jsonEncode(report.toJson());
      expect(sent, isNot(contains('private')));
      expect(sent, isNot(contains('SECRET12')));
      expect(sent, contains('"infer_ip":"never"'));
      for (final kept in [
        'FormatException',
        'FlutterError',
        'PartySession.connect',
        'Phone model',
        '1.2.3',
      ]) {
        expect(sent, contains(kept));
      }
    },
  );
  test('the SDK never follows requests, screens or taps', () {
    final options = SentryFlutterOptions();
    SentryDiagnostics.configure(options);
    expect(options.autoInitializeNativeSdk, isFalse);
    expect(options.sendDefaultPii, isFalse);
    expect(options.tracePropagationTargets, isEmpty);
    expect(options.captureFailedRequests, isFalse);
    expect(options.attachScreenshot, isFalse);
    expect(options.attachViewHierarchy, isFalse);
    expect(options.replay.sessionSampleRate, isNull);
    expect(options.replay.onErrorSampleRate, isNull);
    expect(options.beforeBreadcrumb!(Breadcrumb(message: 'x'), Hint()), isNull);
  });
  test(
    'errors outside a tap or frame reach the listener that has the type',
    () {
      final options = SentryFlutterOptions()
        ..addIntegration(IsolateErrorIntegration());
      SentryDiagnostics.configure(options);
      expect(
        options.integrations.whereType<IsolateErrorIntegration>(),
        isEmpty,
      );
    },
  );
  test('a timing keeps its name and the phone model, not the time zone', () {
    final span = RecordingSentrySpanV2.root(
      traceId: SentryId.newId(),
      name: 'room_create',
      onSpanEnd: (_) async {},
      clock: DateTime.now,
      dscCreator: (_) => throw UnimplementedError(),
      samplingDecision: SentryTracesSamplingDecision(true),
    );
    for (final key in [
      'sentry.origin',
      'device.model',
      'app.version',
      'culture.timezone',
      'device.battery_level',
      'user.id',
    ]) {
      span.setAttribute(key, SentryAttribute.string('x'));
    }
    final options = SentryFlutterOptions();
    SentryDiagnostics.configure(options);
    options.beforeSendSpan!(span, Hint());
    expect(span.attributes.keys, [
      'sentry.origin',
      'device.model',
      'app.version',
    ]);
  });
  test('only fixed operation labels are exposed to the SDKs', () {
    expect(RoomOperation.values.map(eventName), [
      'room_create_attempt',
      'room_lookup_attempt',
    ]);
    expect(RoomOperation.values.map(traceName), ['room_create', 'room_lookup']);
  });
}
