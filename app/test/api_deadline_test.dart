import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:watch_party/api/api_client.dart';

class _Client extends http.BaseClient {
  _Client(this.handle);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handle;
  final requests = <http.BaseRequest>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return handle(request);
  }

  @override
  void close() => closed = true;
}

http.StreamedResponse _party() => http.StreamedResponse(
  Stream.value(
    utf8.encode('{"id":"ABCDEFGH","title":"Movie","hostUserId":"me"}'),
  ),
  201,
);

void main() {
  late _Client transport;
  ApiClient api(TokenProvider token) => ApiClient(
    token: token,
    httpClient: transport,
    base: Uri.parse('https://test.invalid'),
  );

  for (final status in [401, 429, 503]) {
    for (final body in [
      'synthetic-private-body https://private.invalid/j/K7Q2MXAB',
      '{"error":"too_many_requests","userId":"synthetic-private-user",'
          '"url":"https://private.invalid/j/K7Q2MXAB",'
          '"token":"synthetic-private-token"}',
    ]) {
      test('API error rendering omits response details at status $status '
          'for ${body.startsWith('{') ? 'JSON' : 'text'}', () async {
        transport = _Client(
          (_) async =>
              http.StreamedResponse(Stream.value(utf8.encode(body)), status),
        );
        await expectLater(
          api(() async => 'synthetic-auth-token').getParty('K7Q2MXAB'),
          throwsA(
            isA<ApiException>()
                .having((e) => e.status, 'typed status', status)
                .having((e) => e.body, 'typed body', body)
                .having(
                  (e) => e.toString(),
                  'safe error rendering',
                  'ApiException($status)',
                ),
          ),
        );
        expect(transport.requests, hasLength(1));
      });
    }
  }

  Future<void> timeout<T>(WidgetTester tester, Future<T> request) async {
    Object? error;
    var succeeded = false;
    unawaited(
      request.then<void>(
        (_) => succeeded = true,
        onError: (Object e) => error = e,
      ),
    );
    await tester.pump(const Duration(seconds: 9));
    expect(succeeded, isFalse);
    expect(error, isNotNull, reason: 'A stalled request must stop waiting');
    expect(error.toString(), contains('timed out'));
    expect(error.toString(), isNot(contains('private-token')));
    expect(error.toString(), isNot(contains('test.invalid')));
    expect(error.toString(), isNot(contains('/api/')));
    expect(transport.closed, isFalse);
  }

  testWidgets('token lookup times out without sending a late mutation', (
    tester,
  ) async {
    final token = Completer<String?>();
    transport = _Client((_) async => _party());
    final client = api(() => token.future);
    await timeout(tester, client.createParty());
    token.complete('private-token');
    await tester.pump();
    expect(transport.requests, isEmpty);
  });

  testWidgets('stalled response headers abort without retrying the mutation', (
    tester,
  ) async {
    final headers = Completer<http.StreamedResponse>();
    var aborted = false;
    transport = _Client((request) {
      if (request is http.Abortable) {
        request.abortTrigger?.then((_) => aborted = true);
      }
      return headers.future;
    });
    final request = api(() async => 'private-token').createParty();
    await tester.pump();
    await timeout(tester, request);
    expect(aborted, isTrue);
    expect(transport.requests, hasLength(1));
    headers.completeError(StateError('late failure'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('stalled response body aborts and a later request can succeed', (
    tester,
  ) async {
    final body = StreamController<List<int>>();
    var aborted = false;
    transport = _Client((request) async {
      if (transport.requests.length > 1) return _party();
      if (request is http.Abortable) {
        request.abortTrigger?.then((_) {
          aborted = true;
          body.addError(http.RequestAbortedException());
          unawaited(body.close());
        });
      }
      return http.StreamedResponse(body.stream, 201);
    });
    final client = api(() async => 'private-token');
    final request = client.createParty();
    await tester.pump();
    await timeout(tester, request);
    expect(aborted, isTrue);
    final result = await client.createParty();
    expect(result.id, 'ABCDEFGH');
    expect(transport.requests, hasLength(2));
  });

  testWidgets('one deadline spans token, headers and body', (tester) async {
    final token = Completer<String?>();
    final headers = Completer<http.StreamedResponse>();
    final body = StreamController<List<int>>();
    transport = _Client((_) => headers.future);
    Object? error;
    unawaited(
      api(() => token.future)
          .createParty()
          .then<void>((_) {}, onError: (Object e) => error = e),
    );
    await tester.pump(const Duration(seconds: 3));
    token.complete('private-token');
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    headers.complete(http.StreamedResponse(body.stream, 201));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(error, isNotNull);
    expect(error.toString(), contains('timed out'));
    await body.close();
    expect(transport.requests, hasLength(1));
  });

  testWidgets('the configured deadline applies to socket ticket requests', (
    tester,
  ) async {
    final token = Completer<String?>();
    transport = _Client((_) async => _party());
    final client = ApiClient(
      token: () => token.future,
      httpClient: transport,
      requestTimeout: const Duration(seconds: 2),
    );
    Object? error;
    unawaited(
      client
          .partySocketUri('ABCDEFGH')
          .then<void>((_) {}, onError: (Object e) => error = e),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(error, isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(error, isA<ApiTimeoutException>());
    token.complete('private-token');
    await tester.pump();
    expect(transport.requests, isEmpty);
  });

  testWidgets(
    'one request timing out preserves another request on the same client',
    (tester) async {
      final firstHeaders = Completer<http.StreamedResponse>();
      final secondHeaders = Completer<http.StreamedResponse>();
      transport = _Client(
        (_) => transport.requests.length == 1
            ? firstHeaders.future
            : secondHeaders.future,
      );
      final client = api(() async => 'private-token');
      Object? error;
      unawaited(
        client.createParty().then<void>(
          (_) {},
          onError: (Object e) => error = e,
        ),
      );
      await tester.pump(const Duration(seconds: 7));
      final second = client.createParty();
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(error, isA<ApiTimeoutException>());
      secondHeaders.complete(_party());
      expect((await second).id, 'ABCDEFGH');
      firstHeaders.complete(_party());
      await tester.pump();
      expect(transport.requests, hasLength(2));
      expect(transport.closed, isFalse);
    },
  );

  testWidgets(
    'successful requests cancel their deadline and preserve auth and payload',
    (tester) async {
      transport = _Client((_) async => _party());
      final result = await api(() async => 'private-token')
          .createParty(title: 'Movie');
      expect(result.id, 'ABCDEFGH');
      expect(
        transport.requests.single.headers['authorization'],
        'Bearer private-token',
      );
      final request = transport.requests.single as http.Request;
      expect(request.method, 'POST');
      expect(request.url.path, '/api/parties');
      expect(jsonDecode(request.body), containsPair('title', 'Movie'));
      expect(request.body, isNot(contains('private-token')));
      await tester.pump(const Duration(seconds: 20));
      expect(tester.takeException(), isNull);
      expect(transport.closed, isFalse);
    },
  );
}
