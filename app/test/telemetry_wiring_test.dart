import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/telemetry/firebase_telemetry.dart';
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
  test('Flutter faults preserve handlers and expose only the category', () {
    const canary = 'private@example.invalid https://private.invalid/SECRET12';
    final before = FlutterError.onError;
    final dispatcher = PlatformDispatcher.instance;
    final old = dispatcher.onError;
    final reports = <AppFailure>[];
    Object? forwarded;
    Object? uncaught;
    try {
      FlutterError.onError = (e) => forwarded = e.exception;
      dispatcher.onError = (error, stack) {
        uncaught = error;
        return true;
      };
      installErrorReporting(reports.add);
      final problem = FormatException(canary);
      final stack = StackTrace.fromString(canary);
      FlutterError.onError!(
        FlutterErrorDetails(exception: problem, stack: stack, library: canary),
      );
      expect(dispatcher.onError!(problem, stack), isTrue);
      expect(forwarded, same(problem));
      expect(uncaught, same(problem));
      expect(reports, [AppFailure.framework, AppFailure.async]);
      expect(reports.toString(), isNot(contains(canary)));
    } finally {
      FlutterError.onError = before;
      dispatcher.onError = old;
    }
  });
  test('only fixed operation labels are exposed to the SDKs', () {
    expect(RoomOperation.values.map(eventName), [
      'room_create_attempt',
      'room_lookup_attempt',
    ]);
    expect(RoomOperation.values.map(traceName), ['room_create', 'room_lookup']);
    expect(AppFailure.values.map(failureName), [
      'flutter_framework',
      'flutter_uncaught',
    ]);
  });
}
