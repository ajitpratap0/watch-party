import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:watch_party/api/api_client.dart';

class _Client extends http.BaseClient {
  _Client(this.handle);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handle;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handle(request);
}

http.StreamedResponse _response() =>
    http.StreamedResponse(Stream.value(utf8.encode('{"ok":true}')), 200);

void main() {
  test(
    'voice measures headers and streamed body as separate elapsed spans',
    () async {
      final body = StreamController<List<int>>();
      final bodyStarted = Completer<void>();
      body.onListen = () => bodyStarted.complete();
      final headers = Completer<http.StreamedResponse>();
      final sent = Completer<void>();
      final network = Stopwatch();
      final transport = _Client((_) {
        network.start();
        sent.complete();
        return headers.future;
      });
      final api = ApiClient(
        token: () async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return null;
        },
        httpClient: transport,
      );
      final measured = <(int, int)>[];
      final tokenMeasured = <int>[];
      final request = api.voice(
        'ABCDEFGH',
        'ice',
        {},
        tokenMeasured.add,
        (headersMs, bodyMs) => measured.add((headersMs, bodyMs)),
      );
      await sent.future;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      headers.complete(http.StreamedResponse(body.stream, 200));
      await bodyStarted.future;
      expect(
        measured,
        isEmpty,
        reason: 'Headers alone do not complete a response',
      );
      body.add(utf8.encode('{"ok":'));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      body.add(utf8.encode('true}'));
      await body.close();
      expect(await request, {'ok': true});
      network.stop();
      expect(tokenMeasured.single, greaterThanOrEqualTo(80));
      final (headersMs, bodyMs) = measured.single;
      expect(headersMs, greaterThanOrEqualTo(40));
      expect(bodyMs, greaterThanOrEqualTo(60));
      // Token lookup and header waiting must not be counted again in body time.
      expect(
        headersMs + bodyMs,
        lessThanOrEqualTo(network.elapsedMilliseconds + 20),
      );
    },
  );

  for (final latePhase in ['headers', 'body']) {
    testWidgets('expired voice suppresses late $latePhase measurement', (
      tester,
    ) async {
      final headers = Completer<http.StreamedResponse>();
      final body = StreamController<List<int>>();
      var aborted = false;
      final transport = _Client((request) {
        (request as http.Abortable).abortTrigger?.then((_) => aborted = true);
        return headers.future;
      });
      final api = ApiClient(
        token: () async => null,
        httpClient: transport,
        requestTimeout: const Duration(seconds: 2),
      );
      final measured = <(int, int)>[];
      Object? error;
      unawaited(
        api
            .voice('ABCDEFGH', 'ice', {}, null, (h, b) => measured.add((h, b)))
            .then<void>((_) {}, onError: (Object e) => error = e),
      );
      await tester.pump();
      if (latePhase == 'body') {
        headers.complete(http.StreamedResponse(body.stream, 200));
        await tester.pump();
      }
      await tester.pump(const Duration(seconds: 2));
      expect(error, isA<ApiTimeoutException>());
      expect(aborted, isTrue);
      expect(measured, isEmpty);
      if (latePhase == 'headers') {
        headers.complete(http.StreamedResponse(body.stream, 200));
      }
      await tester.pump();
      body.add(utf8.encode('{"ok":true}'));
      await body.close();
      await tester.pump();
      expect(measured, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('concurrent voice responses keep their own callbacks', (
    tester,
  ) async {
    final firstHeaders = Completer<http.StreamedResponse>();
    final secondHeaders = Completer<http.StreamedResponse>();
    var calls = 0;
    final api = ApiClient(
      token: () async => null,
      httpClient: _Client(
        (_) => ++calls == 1 ? firstHeaders.future : secondHeaders.future,
      ),
    );
    final firstMeasurements = <(int, int)>[];
    final secondMeasurements = <(int, int)>[];
    final first = api.voice(
      'ABCDEFGH',
      'ice',
      {},
      null,
      (h, b) => firstMeasurements.add((h, b)),
    );
    final second = api.voice(
      'ABCDEFGH',
      'session',
      {},
      null,
      (h, b) => secondMeasurements.add((h, b)),
    );
    await tester.pump();
    secondHeaders.complete(_response());
    await tester.pump();
    expect(await second, {'ok': true});
    expect(secondMeasurements, hasLength(1));
    expect(firstMeasurements, isEmpty);
    firstHeaders.complete(_response());
    await tester.pump();
    expect(await first, {'ok': true});
    expect(firstMeasurements, hasLength(1));
    expect(secondMeasurements, hasLength(1));
  });

  test('response measurement preserves HTTP errors', () async {
    final api = ApiClient(
      token: () async => null,
      httpClient: _Client(
        (_) async =>
            http.StreamedResponse(Stream.value(utf8.encode('{}')), 403),
      ),
    );
    final measured = <(int, int)>[];
    await expectLater(
      api.voice('ABCDEFGH', 'ice', {}, null, (h, b) => measured.add((h, b))),
      throwsA(isA<ApiException>()),
    );
    expect(measured, hasLength(1));
  });

  test(
    'failed response body preserves errors without a completed measurement',
    () async {
      final failure = StateError('body failed');
      final api = ApiClient(
        token: () async => null,
        httpClient: _Client(
          (_) async => http.StreamedResponse(Stream.error(failure), 200),
        ),
      );
      final measured = <(int, int)>[];
      await expectLater(
        api.voice('ABCDEFGH', 'ice', {}, null, (h, b) => measured.add((h, b))),
        throwsA(same(failure)),
      );
      expect(measured, isEmpty);
    },
  );
}
