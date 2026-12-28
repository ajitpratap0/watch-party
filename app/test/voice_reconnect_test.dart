import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/voice/voice_service.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final statusCode in [429, 503]) {
    test('automatic voice reconnect handles HTTP $statusCode', () async {
      const native = MethodChannel('FlutterWebRTC.Method');
      const events = 'FlutterWebRTC/peerConnectionEventtest-pc';
      final messenger = binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(const MethodChannel(events), (
        _,
      ) async {
        return null;
      });
      messenger.setMockMethodCallHandler(native, (call) async {
        switch (call.method) {
          case 'createPeerConnection':
            return {'peerConnectionId': 'test-pc'};
          case 'getUserMedia':
            // A transport failure may race an initial media failure. Its
            // automatic reconnect must also handle a rejected signalling call.
            await messenger.handlePlatformMessage(
              events,
              const StandardMethodCodec().encodeSuccessEnvelope({
                'event': 'peerConnectionState',
                'state': 'failed',
              }),
              (_) {},
            );
            throw PlatformException(code: 'media_unavailable');
          default:
            return null;
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(native, null);
        messenger.setMockMethodCallHandler(const MethodChannel(events), null);
      });

      var iceCalls = 0;
      final paths = <String>[];
      final announcements = <Map<String, Object?>>[];
      final logs = <String>[];
      final previousDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() => debugPrint = previousDebugPrint);
      final voice = CloudflareVoice(
        api: ApiClient(
          token: () async => 'test-token',
          base: Uri.parse('http://test'),
          httpClient: MockClient((request) async {
            paths.add(request.url.path);
            iceCalls++;
            return iceCalls == 1
                ? http.Response(jsonEncode({'iceServers': []}), 200)
                : http.Response('private upstream diagnostic', statusCode);
          }),
        ),
        code: 'ROOM',
        announce: announcements.add,
      );
      addTearDown(voice.dispose);

      await expectLater(voice.join(), throwsA(anything));
      await Future<void>.delayed(Duration.zero);
      expect(iceCalls, 2);
      expect(voice.hourlyLimitReached, statusCode == 429);
      expect(paths, everyElement('/api/parties/ROOM/voice/ice'));
      expect(voice.status.value, VoiceStatus.failed);
      expect(announcements, contains(equals({'t': 'voice', 'leave': true})));
      expect(logs.join('\n'), isNot(contains('private upstream diagnostic')));
      await voice.leave();
      expect(voice.hourlyLimitReached, isFalse);
    });
  }
  for (final disposing in [false, true]) {
    test(
      '${disposing ? 'dispose' : 'leave'} cancels a pending reconnect',
      () async {
        const native = MethodChannel('FlutterWebRTC.Method');
        const events = 'FlutterWebRTC/peerConnectionEventcancel-pc';
        final messenger = binding.defaultBinaryMessenger;
        final closing = Completer<void>();
        final releaseClose = Completer<void>();
        Future<void> failConnection() => messenger.handlePlatformMessage(
          events,
          const StandardMethodCodec().encodeSuccessEnvelope({
            'event': 'peerConnectionState',
            'state': 'failed',
          }),
          (_) {},
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel(events),
          (_) async => null,
        );
        messenger.setMockMethodCallHandler(native, (call) async {
          switch (call.method) {
            case 'createPeerConnection':
              return {'peerConnectionId': 'cancel-pc'};
            case 'getUserMedia':
              await failConnection();
              throw PlatformException(code: 'media_unavailable');
            case 'peerConnectionClose':
              if (!closing.isCompleted) closing.complete();
              await releaseClose.future;
              return null;
            default:
              return null;
          }
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(native, null);
          messenger.setMockMethodCallHandler(const MethodChannel(events), null);
        });
        var iceCalls = 0;
        final voice = CloudflareVoice(
          api: ApiClient(
            token: () async => 'test-token',
            base: Uri.parse('http://test'),
            httpClient: MockClient((_) async {
              iceCalls++;
              return iceCalls == 1
                  ? http.Response(jsonEncode({'iceServers': []}), 200)
                  : http.Response('{}', 503);
            }),
          ),
          code: 'ROOM',
          announce: (_) {},
        );
        final initialJoin = expectLater(voice.join(), throwsA(anything));
        expect(voice.reserveDictation(() async => true), isNull);
        await closing.future;
        expect(voice.reserveDictation(() async => true), isNull);
        final stopped = disposing ? voice.dispose() : voice.leave();
        expect(voice.reserveDictation(() async => true), isNull);
        releaseClose.complete();
        await initialJoin;
        await stopped;
        await Future<void>.delayed(Duration.zero);
        expect(iceCalls, 1);
        if (!disposing) expect(voice.status.value, VoiceStatus.off);
        // Late events from the closed peer connection must stay ignored.
        await failConnection();
        await Future<void>.delayed(Duration.zero);
        expect(iceCalls, 1);
        if (!disposing) await voice.dispose();
      },
    );
  }
}
