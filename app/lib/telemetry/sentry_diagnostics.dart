import 'dart:async';

import 'package:flutter/services.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import '../build_config.dart';
import 'telemetry.dart';

/// Crash reports and performance timings, sent to Sentry only while the
/// viewer has Diagnostics on. Nothing of the SDK runs before that.
///
/// Reports say what broke and where in the code, never what the app was
/// showing: messages, breadcrumbs, requests and user details are removed here
/// for Dart and in DiagnosticsBridge.kt for Android's own crashes.
class SentryDiagnostics {
  const SentryDiagnostics();

  static const _native = MethodChannel('app.watchparty/diagnostics');

  Future<void> start() async {
    const environment = androidBeta ? 'beta' : 'production';
    await _native.invokeMethod<void>('start', {
      'dsn': sentryDsn,
      'environment': environment,
    });
    await SentryFlutter.init((options) {
      options
        ..dsn = sentryDsn
        ..environment = environment;
      configure(options);
    });
  }

  /// Stop collecting, then forget anything not sent yet.
  Future<void> stop() async {
    await Sentry.close();
    await _native.invokeMethod<void>('stop');
  }

  StopTrace trace(String name) {
    final span = Sentry.startInactiveSpan(name, parentSpan: null);
    return () async => span.end();
  }

  static void configure(SentryFlutterOptions options) {
    // This listener only gets the error as text and hides it from
    // PlatformDispatcher.onError, so every async error arrived as "String".
    options.integrations.whereType<IsolateErrorIntegration>().toList().forEach(
      options.removeIntegration,
    );
    options
      // DiagnosticsBridge.kt starts the Android part, so it can filter as well.
      ..autoInitializeNativeSdk = false
      ..sendDefaultPii = false
      ..tracesSampleRate = 1
      // Room addresses contain invite codes. Never follow or annotate requests.
      ..tracePropagationTargets.clear()
      ..captureFailedRequests = false
      ..recordHttpBreadcrumbs = false
      // Start-up already happened when the viewer turns this on.
      ..enableAutoPerformanceTracing = false
      ..enableUserInteractionTracing = false
      ..enableUserInteractionBreadcrumbs = false
      ..enableAutoNativeBreadcrumbs = false
      ..enablePrintBreadcrumbs = false
      ..maxBreadcrumbs = 0
      ..beforeBreadcrumb = ((_, _) => null)
      ..attachScreenshot = false
      ..attachViewHierarchy = false
      ..beforeSend = ((event, _) => scrub(event))
      ..beforeSendSpan = ((span, _) => scrubSpan(span));
  }

  static const _spanDetails = {
    'device.manufacturer',
    'device.brand',
    'device.model',
    'os.name',
    'os.version',
    'app.version',
    'app.build',
  };

  /// Keep a timing's own fields and the phone and app version. The SDK also
  /// adds the time zone, battery, permissions and more.
  static void scrubSpan(SentrySpanV2 span) {
    for (final key in span.attributes.keys.toList()) {
      if (!key.startsWith('sentry.') && !_spanDetails.contains(key)) {
        span.removeAttribute(key);
      }
    }
  }

  /// Copy only the fields known to be free of private content, so that a new
  /// field in a later SDK is left out rather than sent.
  static SentryEvent scrub(SentryEvent event) => SentryEvent(
    eventId: event.eventId,
    timestamp: event.timestamp,
    level: event.level,
    platform: event.platform,
    release: event.release,
    dist: event.dist,
    environment: event.environment,
    // Without this Sentry looks up the city from the sender's IP address.
    sdk: switch (event.sdk) {
      final sdk? => SdkVersion.fromJson({
        ...sdk.toJson(),
        'settings': {'infer_ip': 'never'},
      }),
      null => null,
    },
    debugMeta: event.debugMeta,
    contexts: Contexts(
      device: switch (event.contexts.device) {
        final device? => SentryDevice(
          manufacturer: device.manufacturer,
          brand: device.brand,
          model: device.model,
          arch: device.arch,
          memorySize: device.memorySize,
          freeMemory: device.freeMemory,
          lowMemory: device.lowMemory,
        ),
        null => null,
      },
      operatingSystem: switch (event.contexts.operatingSystem) {
        final os? => SentryOperatingSystem(name: os.name, version: os.version),
        null => null,
      },
      app: switch (event.contexts.app) {
        final app? => SentryApp(
          version: app.version,
          build: app.build,
          inForeground: app.inForeground,
        ),
        null => null,
      },
      trace: event.contexts.trace,
    ),
    exceptions: event.exceptions
        ?.map(
          (e) => SentryException(
            type: e.type,
            // Messages can quote a chat line, a name or a room address.
            value: null,
            module: e.module,
            threadId: e.threadId,
            stackTrace: e.stackTrace,
            mechanism: switch (e.mechanism) {
              final m? => Mechanism(type: m.type, handled: m.handled),
              null => null,
            },
          ),
        )
        .toList(),
  );
}
