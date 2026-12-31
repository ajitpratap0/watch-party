import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/profile/profile_screen.dart';
import 'package:watch_party/telemetry/telemetry.dart';

import 'support/harness.dart';

class _Backend implements TelemetryBackend {
  final calls = <String>[];
  String? fail;
  Completer<void>? traceStarted;
  Completer<void>? traceStopped;

  void _call(String item) {
    calls.add(item);
    if (fail == item) throw StateError('do not log: private@example.invalid');
  }

  @override
  Future<void> analytics(bool enabled) async => _call('usage $enabled');

  @override
  Future<void> diagnostics(bool enabled, {required bool purge}) async =>
      _call('diagnostics $enabled purge $purge');

  @override
  Future<void> event(RoomOperation op) async => _call('event ${op.name}');

  @override
  Future<Future<void> Function()> start(RoomOperation op) async {
    _call('trace ${op.name}');
    await traceStarted?.future;
    return () async {
      _call('finish ${op.name}');
      await traceStopped?.future;
    };
  }
}

void main() {
  late _Backend backend;
  late Telemetry telemetry;
  int? saved;
  bool pending = false;
  bool failMarkerCreation = false;
  bool failMarkerRead = false;
  bool failMarkerRemoval = false;
  bool failRead = false;
  bool failWrite = false;
  Completer<void>? writing;
  Telemetry create({bool diagnosticsAvailable = true}) => Telemetry(
    diagnosticsAvailable: diagnosticsAvailable,
    backend: backend,
    withdrawalPending: () async {
      if (failMarkerRead) throw StateError('marker read');
      return pending;
    },
    setWithdrawalPending: (bool value) async {
      if (value && failMarkerCreation) throw StateError('marker');
      if (!value && failMarkerRemoval) throw StateError('marker removal');
      pending = value;
    },
    read: () async {
      if (failRead) throw StateError('read');
      return saved;
    },
    write: (bits) async {
      await writing?.future;
      if (failWrite) throw StateError('write');
      saved = bits;
    },
  );
  Future<bool> choose({bool usage = false, bool diagnostics = false}) =>
      telemetry.change(analytics: usage, diagnostics: diagnostics);
  ApiClient client(int status, String body) => ApiClient(
    token: () async => 'synthetic-private-token',
    telemetry: telemetry,
    base: Uri.parse('https://private.example.invalid'),
    httpClient: MockClient((_) async => http.Response(body, status)),
  );
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  setUp(() async {
    saved = null;
    pending = false;
    failMarkerCreation = false;
    failMarkerRead = failMarkerRemoval = false;
    failWrite = failRead = false;
    writing = null;
    backend = _Backend();
    telemetry = create();
    await telemetry.restore();
  });

  test('first launch defaults off and never emits any signal', () async {
    expect(telemetry.analytics || telemetry.diagnostics, isFalse);
    expect(
      backend.calls,
      containsAll(['usage false', 'diagnostics false purge true']),
    );
    backend.calls.clear();
    expect(await client(404, 'private').getParty('PRIVATE1'), isNull);
    await settle();
    expect(backend.calls, isEmpty);
  });

  test(
    'usage emits only fixed events, persists independently and can be revoked',
    () async {
      expect(await choose(usage: true), isTrue);
      telemetry = create();
      await telemetry.restore();
      expect(telemetry.analytics, isTrue);
      expect(telemetry.diagnostics, isFalse);
      backend.calls.clear();
      const body =
          '{"id":"PRIVATE1","hostUserId":"member","title":"Sensitive"}';
      await client(
        201,
        body,
      ).createParty(title: 'Secret', idempotencyKey: 'private');
      await client(200, body).getParty('PRIVATE1');
      await settle();
      expect(backend.calls, ['event create', 'event lookup']);
      expect(await choose(), isTrue);
      telemetry = create();
      await telemetry.restore();
      expect(telemetry.analytics, isFalse);
    },
  );

  test('diagnostics purges old reports on grant, preserves opted-in reports on restart', () async {
    backend.calls.clear();
    writing = Completer<void>();
    final optIn = choose(diagnostics: true);
    await settle();
    expect(saved, isNull);
    expect(backend.calls, ['diagnostics false purge true']);
    writing!.complete();
    expect(await optIn, isTrue);
    expect(backend.calls, contains('diagnostics true purge false'));
    backend.calls.clear();
    telemetry = create();
    await telemetry.restore();
    expect(backend.calls, contains('diagnostics true purge false'));
    expect(telemetry.diagnostics, isTrue);
    expect(telemetry.analytics, isFalse);
    backend.calls.clear();
    await expectLater(
      client(500, 'secret body').getParty('PRIVATE2'),
      throwsA(isA<ApiException>()),
    );
    await settle();
    expect(backend.calls, containsAll(['trace lookup', 'finish lookup']));
    expect(backend.calls.length, 2);
  });

  test(
    'revocation immediately blocks reports even while saving, no stale grant',
    () async {
      expect(await choose(usage: true, diagnostics: true), isTrue);
      backend.calls.clear();
      writing = Completer<void>();
      final off = choose();
      expect(telemetry.diagnostics || telemetry.analytics, isFalse);
      expect(
        backend.calls,
        containsAll(['usage false', 'diagnostics false purge true']),
      );
      expect(await choose(usage: true), isFalse);
      writing!.complete();
      expect(await off, isTrue);
      expect(saved, 0);
    },
  );

  test('slow trace start never delays the API or changes the result', () async {
    expect(await choose(diagnostics: true), isTrue);
    backend.traceStarted = Completer<void>();
    expect(await client(404, '').getParty('PRIVATE3'), isNull);
    expect(backend.calls, isNot(contains('finish lookup')));
    backend.traceStarted!.complete();
    await settle();
    expect(backend.calls, contains('finish lookup'));
  });

  test(
    'revocation drains delayed traces while disabled before a later opt-in',
    () async {
      expect(await choose(diagnostics: true), isTrue);
      backend.traceStarted = Completer<void>();
      await client(404, '').getParty('PRIVATE4');
      backend.calls.clear();
      final withdrawn = choose();
      await settle();
      expect(
        saved,
        0,
        reason: 'do not wait for trace cleanup to revoke the stored grant',
      );
      expect(await choose(diagnostics: true), isFalse);
      backend.traceStarted!.complete();
      expect(await withdrawn, isTrue);
      expect(await choose(diagnostics: true), isTrue);
      expect(
        backend.calls,
        containsAllInOrder([
          'diagnostics false purge true',
          'finish lookup',
          'diagnostics true purge false',
        ]),
      );
      expect(
        backend.calls.where((item) => item == 'finish lookup'),
        hasLength(1),
      );
    },
  );

  test('turning off just analytics preserves diagnostics on restart', () async {
    expect(await choose(usage: true, diagnostics: true), isTrue);
    backend.calls.clear();
    expect(await choose(diagnostics: true), isTrue);
    expect(backend.calls, ['usage false']);
    telemetry = create();
    await telemetry.restore();
    expect(telemetry.analytics, isFalse);
    expect(telemetry.diagnostics, isTrue);
    expect(backend.calls, isNot(contains('diagnostics false purge true')));
  });

  test('a failed purge never commits a fresh opt-in', () async {
    backend.fail = 'diagnostics false purge true';
    expect(await choose(diagnostics: true), isFalse);
    expect(telemetry.needsRetry, isTrue);
    expect(backend.calls, isNot(contains('diagnostics true purge false')));
    expect(saved, 0);
    expect(await choose(usage: true), isFalse);
    backend.fail = null;
    expect(await choose(), isTrue);
    expect(telemetry.needsRetry, isFalse);
  });

  for (final failStop in [false, true]) {
    test(
      'opt-in waits for an already stopping trace (throws=$failStop)',
      () async {
        expect(await choose(diagnostics: true), isTrue);
        backend.traceStopped = Completer<void>();
        await client(404, '').getParty('PRIVATE8');
        await settle();
        expect(backend.calls.last, 'finish lookup');
        final withdrawn = choose();
        await settle();
        expect(saved, 0);
        expect(await choose(diagnostics: true), isFalse);
        if (failStop) {
          backend.traceStopped!.completeError(StateError('failed'));
        } else {
          backend.traceStopped!.complete();
        }
        expect(await withdrawn, isTrue);
        expect(await choose(diagnostics: true), isTrue);
        expect(backend.calls.where((s) => s == 'finish lookup'), hasLength(1));
      },
    );
  }

  test('failed and corrupt reads always disable native flags', () async {
    for (final v in [-1, 4, 100, null]) {
      saved = v;
      failRead = v == null;
      backend.calls.clear();
      telemetry = create();
      await telemetry.restore();
      expect(telemetry.analytics || telemetry.diagnostics, isFalse);
      expect(
        backend.calls,
        containsAll(['usage false', 'diagnostics false purge true']),
      );
    }
  });

  void expectOnlyDisables() {
    const disabled = ['usage false', 'diagnostics false purge true'];
    expect(
      backend.calls,
      everyElement(isIn(disabled)),
      reason: 'No enable, event, trace or error report before fresh consent',
    );
    expect(backend.calls, containsAll(disabled));
    expect(telemetry.analytics || telemetry.diagnostics, isFalse);
  }

  Future<void> restartWithoutSharing() async {
    // Start a new controller with only the persisted state.
    backend = _Backend();
    telemetry = create();
    await telemetry.restore();
    expect(await client(404, 'private').getParty('PRIVATE6'), isNull);
    await settle();
    expectOnlyDisables();
  }

  for (final (grants, keepUsage) in [
    (1, false),
    (2, false),
    (3, false),
    (3, true),
  ]) {
    test('restart before retry never restores a failed withdrawal '
        '(grants=$grants, keepUsage=$keepUsage)', () async {
      expect(
        await choose(usage: grants & 1 != 0, diagnostics: grants & 2 != 0),
        isTrue,
      );
      failWrite = true;
      expect(await choose(usage: keepUsage), isFalse);
      expect(saved, grants);
      expect(telemetry.needsRetry, isTrue);
      expect(telemetry.analytics || telemetry.diagnostics, isFalse);

      failWrite = false;
      await restartWithoutSharing();
      expect(telemetry.needsRetry, isFalse);
      expect(saved, 0);
      expect(pending, isFalse);
    });
  }

  test(
    'restart with a still-failing withdrawal allows only cleanup until retry',
    () async {
      expect(await choose(usage: true, diagnostics: true), isTrue);
      failWrite = true;
      expect(await choose(), isFalse);
      await restartWithoutSharing();
      expect(saved, 3);
      expect(pending, isTrue);
      expect(telemetry.needsRetry, isTrue);
      backend.calls.clear();
      expect(await choose(usage: true), isFalse);
      expect(await choose(diagnostics: true), isFalse);
      expect(backend.calls, isEmpty);

      failWrite = false;
      expect(await choose(), isTrue);
      expect(saved, 0);
      expect(pending, isFalse);
      expect(telemetry.needsRetry, isFalse);
      expectOnlyDisables();
      await restartWithoutSharing();

      backend.calls.clear();
      expect(await choose(usage: true), isTrue);
      expect(await client(404, 'private').getParty('PRIVATE7'), isNull);
      await settle();
      expect(backend.calls, ['usage true', 'event lookup']);
    },
  );

  test(
    'a failed withdrawal marker still clears the grant and permits retry',
    () async {
      expect(await choose(usage: true, diagnostics: true), isTrue);
      backend.calls.clear();
      failMarkerCreation = true;
      expect(await choose(), isFalse);
      expect(saved, 0);
      expect(pending, isFalse);
      expect(telemetry.needsRetry, isTrue);
      expect(telemetry.analytics || telemetry.diagnostics, isFalse);
      expect(await choose(diagnostics: true), isFalse);
      failMarkerCreation = false;
      expect(await choose(), isTrue);
      expect(telemetry.needsRetry, isFalse);
      expectOnlyDisables();
      await restartWithoutSharing();
    },
  );

  test(
    'an unreadable withdrawal marker cannot restore a saved grant',
    () async {
      expect(await choose(usage: true, diagnostics: true), isTrue);
      failMarkerRead = true;
      await restartWithoutSharing();
      expect(saved, 0);
      failMarkerRead = false;
      await restartWithoutSharing();
    },
  );

  test(
    'a failed marker removal keeps both choices off through restart',
    () async {
      expect(await choose(usage: true, diagnostics: true), isTrue);
      failMarkerRemoval = true;
      expect(await choose(usage: true), isFalse);
      expect((saved, pending), (0, true));
      await restartWithoutSharing();
      expect(telemetry.needsRetry, isTrue);
      expect(await choose(usage: true), isFalse);
      failMarkerRemoval = false;
      expect(await choose(), isTrue);
      expect((saved, pending), (0, false));
      expectOnlyDisables();
    },
  );

  test('restart during a delayed grant update respects the pending withdrawal', () async {
    expect(await choose(usage: true, diagnostics: true), isTrue);
    writing = Completer<void>();
    final withdrawal = choose(usage: true);
    await settle();
    // Capture exactly what would survive process death. Drain the old
    // controller before restoring that snapshot so it cannot race the new one.
    final snapshot = (saved, pending);
    writing!.complete();
    expect(await withdrawal, isTrue);
    expect((saved, pending), (1, false));
    expect(snapshot, (3, true));
    (saved, pending) = snapshot;
    writing = null;
    await restartWithoutSharing();
    expect((saved, pending), (0, false));
    expect(telemetry.needsRetry, isFalse);
  });

  testWidgets(
    'a failed withdrawal survives reopening Profile and retry only turns sharing off',
    (tester) async {
      final prefs = await testPrefs();
      Future<void> profile() async {
        await tester.pumpWidget(
          TelemetryScope(
            notifier: telemetry,
            child: app(
              prefs,
              Builder(
                builder: (context) => ProfileView(
                  name: 'Viewer',
                  how: 'Guest',
                  isGuest: false,
                  prefs: prefs,
                  onEdit: null,
                  onLinkGoogle: () {},
                  onSignOut: null,
                  theme: Theme.of(context),
                  errorColor: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      expect(await choose(usage: true, diagnostics: true), isTrue);
      await profile();
      failWrite = true;
      backend.calls.clear();
      await tester.tap(find.text('Diagnostics'));
      await tester.pumpAndSettle();
      expect(find.text('Retry turning off sharing'), findsOneWidget);
      expect(saved, 3);
      expect(telemetry.analytics || telemetry.diagnostics, isFalse);
      await tester.pumpWidget(const SizedBox());
      await profile();
      expect(find.text('Usage analytics'), findsNothing);
      failWrite = false;
      await tester.tap(find.text('Retry turning off sharing'));
      await tester.pumpAndSettle();
      expect(find.text('Retry turning off sharing'), findsNothing);
      expect(saved, 0);
      telemetry = create();
      await telemetry.restore();
      expect(telemetry.analytics || telemetry.diagnostics, isFalse);
      expect(
        backend.calls.where(
          (s) => s.startsWith('diagnostics true') || s == 'usage true',
        ),
        isEmpty,
      );
    },
  );

  test(
    'a build without a reporting address never starts diagnostics',
    () async {
      saved = 3;
      backend.calls.clear();
      telemetry = create(diagnosticsAvailable: false);
      await telemetry.restore();
      expect((telemetry.analytics, telemetry.diagnostics), (true, false));
      expect(await choose(diagnostics: true), isFalse);
      expect(telemetry.analytics, isTrue);
      expect(
        backend.calls.where((item) => item.startsWith('diagnostics true')),
        isEmpty,
      );
    },
  );

  test('failed persistence never enables a service', () async {
    failWrite = true;
    backend.calls.clear();
    expect(await choose(usage: true, diagnostics: true), isFalse);
    expect(telemetry.analytics || telemetry.diagnostics, isFalse);
    expect(
      backend.calls.any(
        (item) => item.startsWith('diagnostics true') || item == 'usage true',
      ),
      isFalse,
    );
  });

  test(
    'if native startup partially fails both services are switched off',
    () async {
      backend.fail = 'diagnostics true purge false';
      expect(await choose(usage: true, diagnostics: true), isFalse);
      expect(saved, 0);
      expect(telemetry.analytics || telemetry.diagnostics, isFalse);
      expect(
        backend.calls.lastIndexOf('usage false'),
        greaterThan(backend.calls.indexOf('usage true')),
      );
      expect(backend.calls.last, 'diagnostics false purge true');
    },
  );

  test(
    'failing telemetry does not swallow or replace a request error',
    () async {
      await choose(usage: true, diagnostics: true);
      for (final failure in ['event lookup', 'trace lookup', 'finish lookup']) {
        backend.fail = failure;
        await expectLater(
          client(503, 'PRIVATE5').getParty('PRIVATE5'),
          throwsA(isA<ApiException>().having((e) => e.status, 'status', 503)),
        );
        await settle();
      }
    },
  );
}
