import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/player_sync.dart';
import 'package:watch_party/sync/drift_stats.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'support/harness.dart';

class _Player implements YoutubePlayerController {
  Completer<double>? reading;
  int reads = 0;
  @override
  YoutubePlayerValue value = YoutubePlayerValue(
    playerState: PlayerState.playing,
  );
  @override
  Future<double> get currentTime {
    reads++;
    return reading?.future ?? Future.value(2);
  }

  @override
  Future<void> loadVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {}

  @override
  Stream<YoutubePlayerValue> get stream => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends FakeSession {
  @override
  int serverNow() => 1000;
}

class _Voice extends CloudflareVoice {
  _Voice(String code) : super(api: fakeApi(), code: code, announce: (_) {});

  @override
  bool recovering = false;

  @override
  bool hourlyLimitReached = false;

  @override
  VoiceJoinTimings? lastJoinTimings;
}

void main() {
  const guest = Member(id: 'private-id', name: 'Private name');
  late FakeSession session;
  late DriftStats stats;
  late _Voice voice;
  late bool playing;
  late List<String> copies;

  void show({
    ConnectionStatus status = ConnectionStatus.connected,
    String host = 'host',
    String media = 'abcdefghijk',
  }) {
    session.show(
      me: guest,
      members: const [guest],
      host: host,
      status: status,
      state: PlaybackState(
        mediaId: media,
        mediaTitle: 'Private title',
        playing: true,
        position: 1,
        refTime: 0,
        rate: 1,
        version: 1,
      ),
    );
  }

  setUp(() {
    session = _Session();
    show();
    stats = DriftStats();
    playing = true;
    copies = [];
    voice = _Voice(session.code);
  });

  tearDown(() async {
    session.dispose();
    await voice.dispose();
  });

  Future<void> mount(
    WidgetTester tester, {
    Future<void> Function()? onCopy,
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copies.add((call.arguments as Map)['text'] as String);
          await onCopy?.call();
        }
        return null;
      },
    );
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              size: const Size(360, 640),
              textScaler: TextScaler.linear(scale),
            ),
            child: SyncStatsSheet(
              session: session,
              stats: stats,
              voice: voice,
              localPlaying: () => playing,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> copy(WidgetTester tester) async {
    await tester.tap(find.text('Copy report'));
    await tester.pump();
  }

  for (final host in [false, true]) {
    for (final measured in [false, true]) {
      testWidgets('playback guidance reflects host=$host, measured=$measured', (
        tester,
      ) async {
        if (host) show(host: guest.id);
        if (measured) {
          stats.add(const DriftSample(at: 1, drift: 0.1, corrected: false));
        }
        await mount(tester, scale: 1.5);
        if (host) {
          expect(find.textContaining('Host readings'), findsOneWidget);
          expect(find.textContaining('this phone'), findsOneWidget);
          expect(find.textContaining('their device'), findsOneWidget);
          expect(find.textContaining('Guest target'), findsNothing);
        } else if (measured) {
          expect(find.textContaining('Guest target'), findsOneWidget);
          expect(
            find.textContaining('95th percentile below 0.25 s'),
            findsOneWidget,
          );
        } else {
          expect(find.textContaining('this phone plays'), findsOneWidget);
          expect(find.textContaining('room’s YouTube video'), findsOneWidget);
        }
        expect(find.textContaining('both players'), findsNothing);
        await copy(tester);
        expect(copies.single, contains('# role ${host ? 'host' : 'guest'}'));
        expect(copies.single, contains('# samples ${measured ? 1 : 0},'));
        expect(copies.single, isNot(contains('readings start')));
        expect(copies.single, isNot(contains('Check guests')));
        expect(copies.single, isNot(contains('Guest target')));
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final combined in [true, false]) {
    testWidgets('voice stages are visible and safe to copy, combined=$combined', (
      tester,
    ) async {
      voice.status.value = VoiceStatus.live;
      voice.lastJoinMs = 1500;
      voice.lastJoinTimings = VoiceJoinTimings(
        combined: combined,
        setupMs: 200,
        captureMs: 100,
        offerMs: 300,
        publishMs: 400,
        transportMs: 500,
        audioRoutingMs: 20,
        iceGatheringWaitMs: 250,
        iceGatheringTimedOut: combined,
        answerApplicationMs: 17,
        iceRequestMs: 190,
        iceTokenMs: 12,
        iceHeadersMs: 130,
        iceBodyMs: 4,
        publishHeadersMs: combined ? 270 : null,
        publishBodyMs: combined ? 5 : null,
        publishTokenMs: combined ? 13 : null,
        workerIce: const VoiceIceTimings(authMs: 2, lookupMs: 3, roomMs: 90),
        workerPublishRoute: combined
            ? const VoiceIceTimings(authMs: 1, lookupMs: 9, roomMs: 120)
            : null,
        workerPublish: combined
            ? const VoicePublishTimings(
                quotaMs: 2,
                sessionMs: 40,
                ownershipMs: 3,
                tracksMs: 50,
              )
            : null,
      );
      await mount(tester, scale: 1.5);
      final path = combined ? 'combined' : 'legacy';
      final detail =
          '$path · setup 200 ms · mic 100 ms · offer 300 ms · '
          'publish 400 ms · transport 500 ms';
      await tester.scrollUntilVisible(
        find.text('Last join · $path'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Total · 1500 ms'), findsOneWidget);
      expect(find.textContaining('last connection in'), findsNothing);
      for (final (label, elapsed) in [
        ('Setup', 200),
        ('Microphone', 100),
        ('Offer', 300),
        ('Publish', 400),
        ('Transport', 500),
      ]) {
        final stageRow = find.ancestor(
          of: find.text(label),
          matching: find.byType(Row),
        );
        expect(stageRow, findsOneWidget);
        expect(
          find.descendant(of: stageRow, matching: find.text('$elapsed ms')),
          findsOneWidget,
        );
      }
      expect(find.textContaining('ICE request includes token'), findsNothing);
      await copy(tester);
      expect(copies.single, contains(detail));
      expect(copies.single, contains('last connection in 1500 ms'));
      await tester.scrollUntilVisible(
        find.text('Technical details'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Technical details'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Technical details'));
      await tester.pumpAndSettle();
      expect(
        copies.single,
        contains(
          'setup includes audio routing 20 ms and ICE request 190 ms (parallel)',
        ),
      );
      for (final requestDetail in [
        'ICE request to headers 130 ms',
        'ICE response body 4 ms',
      ]) {
        expect(find.text(requestDetail), findsOneWidget);
        expect(copies.single, contains(requestDetail));
      }
      for (final requestDetail in [
        'publish request to headers 270 ms',
        'publish response body 5 ms',
      ]) {
        expect(
          find.text(requestDetail),
          combined ? findsOneWidget : findsNothing,
        );
        expect(copies.single.contains(requestDetail), combined);
      }
      const tokenDetail = 'ICE request includes token lookup 12 ms';
      expect(find.text(tokenDetail), findsOneWidget);
      expect(copies.single, contains(tokenDetail));
      expect(copies.single, isNot(contains('test-token')));
      expect(
        copies.single.contains('publish includes token lookup 13 ms'),
        combined,
      );
      const iceDetail =
          'ICE request includes Worker auth 2 ms · lookup 3 ms · room 90 ms';
      expect(find.textContaining(iceDetail), findsOneWidget);
      expect(copies.single, contains(iceDetail));
      const routeDetail =
          'publish request includes Worker auth 1 ms · lookup 9 ms · room 120 ms (room includes Worker publication phases)';
      expect(
        find.textContaining(routeDetail),
        combined ? findsOneWidget : findsNothing,
      );
      expect(copies.single.contains(routeDetail), combined);
      final workerDetail =
          'publish includes Worker quota 2 ms · session 40 ms · ownership 3 ms · tracks 50 ms';
      expect(
        find.textContaining('setup includes audio routing 20 ms'),
        findsOneWidget,
      );
      expect(
        find.textContaining(workerDetail),
        combined ? findsOneWidget : findsNothing,
      );
      expect(
        copies.single,
        combined ? contains(workerDetail) : isNot(contains(workerDetail)),
      );
      final gatheringDetail =
          'offer includes ICE gathering wait 250 ms (${combined ? 'timed out' : 'complete'})';
      expect(find.textContaining(gatheringDetail), findsOneWidget);
      expect(copies.single, contains(gatheringDetail));
      expect(
        copies.single,
        contains('publish includes answer application 17 ms'),
      );
      expect(copies.single, isNot(contains(session.code)));
      expect(copies.single, isNot(contains('Private name')));
      expect(tester.takeException(), isNull);
      voice.lastJoinMs = 1501;
      await tester.pump(const Duration(seconds: 1));
      await copy(tester);
      expect(find.text('Last join · $path'), findsNothing);
      expect(find.textContaining('last connection in 1501 ms'), findsOneWidget);
      expect(find.text('Technical details'), findsNothing);
      expect(copies.last, isNot(contains(iceDetail)));
      expect(copies.last, isNot(contains(tokenDetail)));
      voice.lastJoinMs = null;
      await tester.pump(const Duration(seconds: 1));
      await copy(tester);
      expect(copies.last, isNot(contains(detail)));
      expect(copies.last, isNot(contains('setup includes')));
      expect(copies.last, isNot(contains('publish includes Worker')));
    });
  }

  for (final (label, combined, iceHeaders, iceBody, publishHeaders, publishBody)
      in [
        ('missing', true, null, null, null, null),
        ('zero', true, 0, 0, 0, 0),
        ('partial', true, 0, null, null, 0),
        ('legacy', false, 2, 3, 4, 5),
      ]) {
    testWidgets('request timing details handle $label measurements', (
      tester,
    ) async {
      voice.status.value = VoiceStatus.live;
      voice.lastJoinMs = 15;
      voice.lastJoinTimings = VoiceJoinTimings(
        combined: combined,
        setupMs: 1,
        captureMs: 2,
        offerMs: 3,
        publishMs: 4,
        transportMs: 5,
        iceHeadersMs: iceHeaders,
        iceBodyMs: iceBody,
        publishHeadersMs: publishHeaders,
        publishBodyMs: publishBody,
      );
      await mount(tester, scale: 1.5);
      await copy(tester);
      final measured = [
        if (iceHeaders != null) 'ICE request to headers $iceHeaders ms',
        if (iceBody != null) 'ICE response body $iceBody ms',
        if (combined && publishHeaders != null)
          'publish request to headers $publishHeaders ms',
        if (combined && publishBody != null)
          'publish response body $publishBody ms',
      ];
      await tester.scrollUntilVisible(
        find.text('Last join · ${combined ? 'combined' : 'legacy'}'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      if (measured.isNotEmpty) {
        await tester.scrollUntilVisible(
          find.text('Technical details').hitTestable(),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('Technical details'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Technical details'));
        await tester.pumpAndSettle();
      } else {
        expect(find.text('Technical details'), findsNothing);
      }
      for (final prefix in [
        'ICE request to headers',
        'ICE response body',
        'publish request to headers',
        'publish response body',
      ]) {
        final expected = measured.where((line) => line.startsWith(prefix));
        if (expected.isEmpty) {
          expect(find.textContaining(prefix), findsNothing);
          expect(copies.single, isNot(contains(prefix)));
        } else {
          expect(find.text(expected.single), findsOneWidget);
          expect(copies.single, contains(expected.single));
        }
      }
      expect(copies.single, isNot(contains('token lookup')));
      expect(copies.single, isNot(contains('Worker')));
      expect(copies.single, isNot(contains('null ms')));
      expect(copies.single, isNot(contains(session.code)));
      expect(tester.takeException(), isNull);
    });
  }

  for (final recovering in [false, true]) {
    testWidgets(
      'last join stays historical during failed/recovering=$recovering',
      (tester) async {
        show(media: 'nf:private');
        voice.status.value = VoiceStatus.failed;
        voice.recovering = recovering;
        voice.lastRecoveryMs = 90;
        voice.lastJoinMs = 15;
        voice.lastJoinTimings = const VoiceJoinTimings(
          combined: false,
          setupMs: 1,
          captureMs: 2,
          offerMs: 3,
          publishMs: 4,
          transportMs: 5,
        );
        await mount(tester, scale: 2);
        await tester.scrollUntilVisible(
          find.text('Last join · legacy'),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Total · 15 ms'), findsOneWidget);
        expect(
          find.textContaining(recovering ? 'transport reconnecting' : 'failed'),
          findsOneWidget,
        );
        expect(find.textContaining('last recovery in 90 ms'), findsOneWidget);
        await copy(tester);
        expect(
          copies.single,
          contains(
            '# voice ${recovering ? 'transport reconnecting' : 'failed'}',
          ),
        );
        expect(copies.single, contains('last recovery in 90 ms'));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('retains hourly limit in displayed and copied report', (
    tester,
  ) async {
    voice.status.value = VoiceStatus.failed;
    voice.hourlyLimitReached = true;
    await mount(tester, scale: 1.5);
    await tester.scrollUntilVisible(
      find.textContaining('hourly voice limit reached'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('hourly voice limit reached'), findsOneWidget);
    await copy(tester);
    expect(copies.single, contains('hourly voice limit reached'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('voice report separates an outage from the last join', (
    tester,
  ) async {
    voice.status.value = VoiceStatus.live;
    voice.lastJoinMs = 230;
    voice.recovering = true;
    await mount(tester);
    await copy(tester);
    expect(copies.single, contains('# voice transport reconnecting'));
    expect(copies.single, isNot(contains('last recovery')));
    voice.recovering = false;
    voice.lastRecoveryMs = 1450;
    await tester.pump(const Duration(seconds: 1));
    await tester.scrollUntilVisible(
      find.textContaining('last recovery in 1450 ms'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await copy(tester);
    expect(
      copies.last,
      contains(
        '# voice live · last connection in 230 ms · last recovery in 1450 ms',
      ),
    );
    expect(copies.last, isNot(contains('reconnecting')));
  });

  testWidgets(
    'voice-only report works without drift or a clock and excludes identifiers',
    (tester) async {
      show(media: 'nf:private');
      voice.status.value = VoiceStatus.failed;
      session.voicePeers = const [
        VoicePeer(
          conn: 'private-conn',
          userId: 'private-id',
          sessionId: 'private-session',
          track: 'mic',
          muted: true,
        ),
      ];
      await mount(tester, scale: 1.4);
      await copy(tester);
      final report = copies.single;
      expect(report, contains('# role guest'));
      expect(report, contains('# voice failed'));
      expect(report, contains('# samples 0, corrections 0'));
      expect(report, contains('# p95_abs_drift_s unknown'));
      expect(
        report,
        contains('# clock_offset_ms unknown, best_rtt_ms unknown'),
      );
      expect(report, endsWith('at_ms,drift_s,corrected,rtt_ms'));
      expect(report.toLowerCase(), isNot(contains('private')));
      expect(report, isNot(contains(session.code)));
      expect(find.text('Report copied'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'copy reflects fresh samples, stops showing current drift on pause or reconnect, and respects reset',
    (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      session.client.clock.addSample(sentMs: 10, serverMs: 25, receivedMs: 20);
      stats.add(DriftSample(at: now - 8000, drift: 0.25, corrected: true));
      stats.add(DriftSample(at: now, drift: -0.125, corrected: false));
      await mount(tester);
      expect(find.text('-0.125 s'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      await copy(tester);
      expect(copies.last, contains('# current_drift_s -0.125'));
      expect(copies.last, contains('# p95_abs_drift_s 0.250'));
      expect(
        copies.last,
        contains('# sample_span_ms 8000, longest_gap_ms 8000'),
      );
      expect(copies.last, contains('# clock_offset_ms 10, best_rtt_ms 10'));
      playing = false;
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('-0.125 s'), findsNothing);
      await copy(tester);
      expect(copies.last, contains('# current_drift_s unknown'));
      playing = true;
      show(status: ConnectionStatus.reconnecting);
      await tester.pump(const Duration(seconds: 1));
      await copy(tester);
      expect(copies.last, contains('# connection reconnecting'));
      expect(copies.last, contains('# current_drift_s unknown'));
      expect(copies.last, contains('# clock_offset_ms unknown'));
      expect(copies.last, contains('# samples 2, corrections 1'));
      await tester.tap(find.text('Reset'));
      await tester.pump();
      await copy(tester);
      expect(copies.last, contains('# samples 0, corrections 0'));
      expect(copies.last, isNot(contains('-0.125')));
    },
  );

  testWidgets(
    'a p95 just under the target stays distinguishable after rounding',
    (tester) async {
      stats.add(const DriftSample(at: 1, drift: 0.2499, corrected: false));
      await mount(tester);
      expect(find.text('<0.250 s'), findsOneWidget);
      await copy(tester);
      expect(copies.single, contains('# p95_under_250_ms true'));
    },
  );

  testWidgets(
    'clipboard confirms only a completed write and recovers from errors',
    (tester) async {
      final pending = Completer<void>();
      await mount(
        tester,
        onCopy: () async {
          if (copies.length == 1) await pending.future;
        },
      );
      await copy(tester);
      expect(find.text('Report copied'), findsNothing);
      pending.completeError(
        PlatformException(code: 'clipboard_error', message: 'private error'),
      );
      await tester.pump();
      expect(find.text('Report copied'), findsNothing);
      expect(find.text('Couldn’t copy. Try again.'), findsOneWidget);
      expect(find.textContaining('private error'), findsNothing);
      await copy(tester);
      expect(find.text('Report copied'), findsOneWidget);
    },
  );

  testWidgets('a late clipboard result after closing the sheet is safe', (
    tester,
  ) async {
    final pending = Completer<void>();
    await mount(tester, onCopy: () => pending.future);
    await copy(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  for (final change in [
    'handover',
    'handover and back',
    'reset',
    'disconnect',
  ]) {
    testWidgets('ignore the outstanding player reading after $change', (
      tester,
    ) async {
      session.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
      final player = _Player();
      final sync = PlayerSync(session, player, now: tester.binding.clock.now);
      try {
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 4));
        expect(sync.stats.samples, isNotEmpty);
        final previous = player.reads;
        player.reading = Completer<double>();
        await tester.pump(const Duration(seconds: 1));
        expect(player.reads, previous + 1);
        if (change == 'reset') {
          sync.stats.clear();
        } else if (change == 'disconnect') {
          show(status: ConnectionStatus.reconnecting);
        } else {
          session.show(members: const [guest], me: guest, host: guest.id);
          if (change == 'handover and back') {
            session.show(members: const [guest], me: guest, host: 'host');
          }
        }
        final before = sync.stats.samples;
        player.reading!.complete(2);
        await tester.pump();
        expect(sync.stats.samples, before);
      } finally {
        sync.dispose();
      }
    });
  }

  test('same-role reconnects preserve the run, handovers and new titles start a fresh run', () {
    final sync = PlayerSync(session, _Player());
    addTearDown(sync.dispose);
    const sample = DriftSample(at: 1, drift: 0.4, corrected: true);
    sync.stats.add(sample);
    show(status: ConnectionStatus.reconnecting);
    show();
    expect(sync.stats.samples, [sample]);
    show(host: guest.id);
    expect(sync.stats.samples, isEmpty);
    sync.stats.add(sample);
    show(host: guest.id, media: 'nf:new');
    expect(sync.stats.samples, isEmpty);
  });
}
