import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/local_job.dart';
import 'package:watch_party/party/message_translation.dart';

class Fake implements TranslationEngine {
  final calls = <TranslationRequest>[];
  final pending = Completer<TranslationReply>();
  bool cancelled = false;
  @override
  Future<TranslationReply> run(TranslationRequest req) async {
    calls.add(req);
    if (req.action == TranslationAction.check) {
      return const TranslationReply(TranslationStatus.available);
    }
    if (req.action == TranslationAction.cancel) {
      cancelled = true;
      return const TranslationReply(TranslationStatus.cancelled);
    }
    return pending.future;
  }
}

Widget message(String text) => MaterialApp(
  home: Scaffold(
    body: TranslationScope(
      engine: const NativeTranslation(),
      revision: 1,
      blocked: false,
      child: ListView(
        children: [
          Text(text),
          MessageTranslation(id: 'a', text: text),
        ],
      ),
    ),
  ),
);

Future<void> choose(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('retry keeps clock time and durations in sentence context', (
    tester,
  ) async {
    for (final (source, retry, output, expected) in [
      (
        'अभी तो 9:15 ही हुए हैं। हमारे पास अभी 10 मिनट हैं।',
        'अभी तो 731 ही हुए हैं। हमारे पास अभी 732 मिनट हैं।',
        'It is only 731. We still have 732 minutes.',
        'It is only 9:15. We still have 10 minutes.',
      ),
      (
        'तस्वीर के करीब 2 सेकंड बाद आवाज़ आती है।',
        'तस्वीर के करीब 731 सेकंड बाद आवाज़ आती है।',
        'Sound comes about 731 seconds after the picture.',
        'Sound comes about 2 seconds after the picture.',
      ),
      ('बस 731 मिनट', 'बस 732 मिनट', 'Only 732 minutes', 'Only 731 minutes'),
    ]) {
      final sent = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        NativeTranslation.channel,
        (call) async {
          if (call.method == 'check') return {'status': 'available'};
          sent.add(call.arguments['text']);
          return {
            'status': 'ok',
            'text': sent.length == 1 ? 'Lost markers' : output,
          };
        },
      );
      await tester.pumpWidget(message(source));
      await choose(tester, 'Translate');
      await choose(tester, 'Hindi → English');
      expect(sent, [ProtectedMessage.parse(source)!.masked, retry]);
      expect(find.textContaining(expected), findsOneWidget);
      expect(find.text(source), findsOneWidget);
    }
  });

  testWidgets(
    'skip retries for mixed tokens, attached digits or provider failure',
    (tester) async {
      for (final (source, status) in [
        ('अब 3 मिनट 🎉', 'ok'),
        ('अब 3 मिनट example.org', 'ok'),
        ('मत चलाओ A3', 'ok'),
        ('अब 3 मिनट', 'failed'),
      ]) {
        var calls = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          NativeTranslation.channel,
          (call) async {
            if (call.method == 'check') return {'status': 'available'};
            calls++;
            return {'status': status, 'text': 'Missing marker'};
          },
        );
        await tester.pumpWidget(message(source));
        await choose(tester, 'Translate');
        await choose(tester, 'Hindi → English');
        expect(calls, 1);
        expect(find.textContaining('Translation failed'), findsOneWidget);
        expect(find.text(source), findsOneWidget);
      }
    },
  );

  testWidgets('numeric retry rejects changed aliases and never retries again', (
    tester,
  ) async {
    const source = 'पहले 3 फिर 4 मिनट';
    for (final bad in [
      'Wait 732 then 731',
      'Wait 731 then 731',
      'Wait 731',
      'Wait 731 then 733',
      'Wait 731 then 732 for 9',
      'Wait 731 then 732pm',
      'Wait 731 then x732',
      'Wait 731 then 732 🎉',
      'Wait 731 then ⟦2⟧',
    ]) {
      var calls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        NativeTranslation.channel,
        (call) async {
          if (call.method == 'check') return {'status': 'available'};
          calls++;
          return {
            'status': 'ok',
            'text': calls == 1 ? 'Wait ⟦2⟧ then ⟦1⟧' : bad,
          };
        },
      );
      await tester.pumpWidget(message(source));
      await choose(tester, 'Translate');
      await choose(tester, 'Hindi → English');
      expect(calls, 2);
      expect(
        find.textContaining('Translation failed'),
        findsOneWidget,
        reason: bad,
      );
      expect(find.text(source), findsOneWidget);
    }
  });

  testWidgets('cancelling either translation discards late numeric output', (
    tester,
  ) async {
    for (final stopAt in [1, 2]) {
      final pending = Completer<String>();
      var calls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        NativeTranslation.channel,
        (call) async {
          if (call.method == 'check') return {'status': 'available'};
          if (call.method == 'cancel') return {'status': 'cancelled'};
          calls++;
          return {
            'status': 'ok',
            'text': calls == stopAt ? await pending.future : 'Lost marker',
          };
        },
      );
      await tester.pumpWidget(message('बस 2 मिनट'));
      await choose(tester, 'Translate');
      await choose(tester, 'Hindi → English');
      await choose(tester, 'Cancel translation');
      pending.complete(stopAt == 1 ? 'Missing' : 'Only 731 minutes');
      await tester.pumpAndSettle();
      expect(calls, stopAt);
      expect(find.textContaining('Only'), findsNothing);
      expect(find.text('Translation cancelled.'), findsOneWidget);
    }
  });

  testWidgets('speech keeps translation and pack checks out of the provider', (
    tester,
  ) async {
    final speech = Object();
    expect(LocalJob.tryAcquire(speech), isTrue);
    addTearDown(() => LocalJob.release(speech));
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeTranslation.channel,
      (call) async {
        calls.add(call);
        return {'status': 'available'};
      },
    );
    await tester.pumpWidget(message('Wait'));
    await choose(tester, 'Translate');
    await choose(tester, 'Manage language packs');
    await choose(tester, 'Check English → Hindi');
    expect(calls, isEmpty);
    expect(find.textContaining('busy'), findsOneWidget);
    LocalJob.release(speech);
    await choose(tester, 'Check English → Hindi');
    expect(calls.single.method, 'check');
    expect(LocalJob.tryAcquire(speech), isTrue);
  });

  testWidgets('a cancelled translation cannot unlock a later dictation', (
    tester,
  ) async {
    final fake = Fake();
    final speech = Object();
    addTearDown(() => LocalJob.release(speech));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TranslationScope(
            engine: fake,
            revision: 1,
            blocked: false,
            child: const MessageTranslation(id: 'a', text: 'Wait'),
          ),
        ),
      ),
    );
    await choose(tester, 'Translate');
    await choose(tester, 'English → Hindi');
    expect(fake.calls.last.action, TranslationAction.translate);
    expect(LocalJob.tryAcquire(speech), isFalse);
    await choose(tester, 'Cancel translation');
    expect(fake.cancelled, isTrue);
    expect(LocalJob.tryAcquire(speech), isTrue);
    fake.pending.complete(const TranslationReply(TranslationStatus.ok, 'रुको'));
    await tester.pumpAndSettle();
    expect(LocalJob.tryAcquire(Object()), isFalse);
    expect(find.textContaining('रुको'), findsNothing);
  });

  testWidgets('mixed, Romanized and short replies require a manual choice', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeTranslation.channel,
      (call) async {
        calls.add(call);
        return {'status': 'unsupported'};
      },
    );
    for (final original in [
      'एक मिनट, subtitles अभी load नहीं हुए',
      'Ruko yaar',
      'ok',
    ]) {
      await tester.pumpWidget(message(original));
      await choose(tester, 'Translate');
      expect(find.textContaining('Mixed'), findsOneWidget);
      expect(find.text('Hindi → English'), findsOneWidget);
      expect(find.text('English → Hindi'), findsOneWidget);
      await choose(tester, 'Keep original');
      expect(find.text(original), findsOneWidget);
      expect(calls, isEmpty);
    }
    await choose(tester, 'Translate');
    await choose(tester, 'Hindi → English');
    expect(calls.single.arguments, {'source': 'hi', 'target': 'en'});
    expect(
      find.text('Hindi → English is unavailable on this device.'),
      findsOneWidget,
    );
    expect(find.text('ok'), findsOneWidget);
    await tester.pumpWidget(message('ちょっと待って'));
    expect(find.text('Translate'), findsNothing);
  });

  testWidgets('checking, downloading and removing packs never sends chat', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeTranslation.channel,
      (call) async {
        calls.add(call);
        return {
          'status': switch (call.method) {
            'check' =>
              call.arguments['source'] == 'hi' ? 'missing' : 'available',
            'download' => 'available',
            'remove' => 'removed',
            _ => 'failed',
          },
        };
      },
    );
    await tester.pumpWidget(message('Ruko'));
    await choose(tester, 'Translate');
    await choose(tester, 'Manage language packs');
    expect(calls, isEmpty);
    await choose(tester, 'Check English → Hindi');
    expect(
      find.text('English → Hindi is installed on this device.'),
      findsOneWidget,
    );
    await choose(tester, 'Check Hindi → English');
    expect(find.text('Hindi → English needs a download.'), findsOneWidget);
    expect(find.text('Remove Hindi pack'), findsNothing);
    await choose(tester, 'Download on Wi-Fi (about 30 MB)');
    expect(
      find.text('Hindi → English is installed on this device.'),
      findsOneWidget,
    );
    await choose(tester, 'Remove Hindi pack');
    expect(find.text('Hindi pack removed.'), findsOneWidget);
    expect(calls.map((c) => c.method), [
      'check',
      'check',
      'download',
      'remove',
    ]);
    expect(calls.first.arguments, {'source': 'en', 'target': 'hi'});
    for (final call in calls.skip(1)) {
      expect(call.arguments, {'source': 'hi', 'target': 'en'});
    }
  });

  testWidgets(
    'a storage failure cannot translate or reuse a withdrawn result',
    (tester) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        NativeTranslation.channel,
        (call) async {
          calls.add(call);
          return switch (call.method) {
            'check' => {'status': calls.length == 1 ? 'available' : 'missing'},
            'translate' => {'status': 'ok', 'text': 'Wait'},
            _ => {'status': 'failed'},
          };
        },
      );
      await tester.pumpWidget(message('रुको'));
      await choose(tester, 'Translate');
      await choose(tester, 'Hindi → English');
      expect(find.textContaining('Wait'), findsOneWidget);
      await choose(tester, 'Translate');
      await choose(tester, 'Keep original');
      await choose(tester, 'Translate');
      await choose(tester, 'Hindi → English');
      await choose(tester, 'Download on Wi-Fi (about 30 MB)');
      expect(calls.map((c) => c.method), [
        'check',
        'translate',
        'check',
        'download',
      ]);
      expect(find.textContaining('storage'), findsOneWidget);
      expect(find.text('रुको'), findsOneWidget);
      expect(find.textContaining('Wait'), findsNothing);
    },
  );

  testWidgets('a rejected direction leaves its reverse available', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeTranslation.channel,
      (call) async {
        calls.add(call);
        if (call.arguments['source'] == 'en') return {'status': 'unsupported'};
        if (call.method == 'check') return {'status': 'available'};
        return {'status': 'ok', 'text': 'Wait'};
      },
    );
    await tester.pumpWidget(message('Ruko'));
    await choose(tester, 'Translate');
    await choose(tester, 'English → Hindi');
    expect(
      find.text('English → Hindi is unavailable on this device.'),
      findsOneWidget,
    );
    await choose(tester, 'Translate');
    await choose(tester, 'Hindi → English');
    expect(calls.map((call) => call.method), ['check', 'check', 'translate']);
    expect(calls.last.arguments, {
      'source': 'hi',
      'target': 'en',
      'text': 'Ruko',
    });
    expect(find.textContaining('Wait'), findsOneWidget);
    expect(find.text('Ruko'), findsOneWidget);
  });

  testWidgets('removing the shared pack invalidates both cached directions', (
    tester,
  ) async {
    var installed = true;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeTranslation.channel,
      (call) async {
        if (call.method == 'remove') {
          installed = false;
          return {'status': 'removed'};
        }
        if (call.method == 'check') {
          return {'status': installed ? 'available' : 'missing'};
        }
        return {
          'status': 'ok',
          'text': call.arguments['source'] == 'hi' ? 'Stay' : 'रुकें',
        };
      },
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: TranslationScope(
            engine: NativeTranslation(),
            revision: 1,
            blocked: false,
            child: Column(
              children: [
                MessageTranslation(id: 'a', text: 'Wait'),
                MessageTranslation(id: 'b', text: 'रुको'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Translate').first);
    await tester.pumpAndSettle();
    await choose(tester, 'English → Hindi');
    await tester.tap(find.text('Translate').last);
    await tester.pumpAndSettle();
    await choose(tester, 'Hindi → English');
    expect(find.textContaining('Stay'), findsOneWidget);
    expect(find.textContaining('रुकें'), findsOneWidget);
    await tester.tap(find.text('Translate').first);
    await tester.pumpAndSettle();
    await choose(tester, 'Remove Hindi pack');
    expect(find.textContaining('Stay'), findsNothing);
    expect(find.textContaining('रुकें'), findsNothing);
    await tester.tap(find.text('Translate').last);
    await tester.pumpAndSettle();
    await choose(tester, 'Hindi → English');
    expect(find.text('Hindi → English needs a download.'), findsOneWidget);
  });

  testWidgets('Apple pack consent stays separate from translation', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeTranslation.channel,
      (call) async {
        calls.add(call);
        return {'status': call.method == 'check' ? 'missing' : 'available'};
      },
    );
    await tester.pumpWidget(message('Wait'));
    await choose(tester, 'Translate');
    await choose(tester, 'Manage language packs');
    await choose(tester, 'Check English → Hindi');
    await choose(tester, 'Review system download');
    expect(
      find.text('English → Hindi is installed on this device.'),
      findsOneWidget,
    );
    expect(find.text('Remove Hindi pack'), findsNothing);
    expect(calls.map((call) => call.method), ['check', 'download']);
    for (final call in calls) {
      expect(call.arguments, {'source': 'en', 'target': 'hi'});
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('no pilot direction is available on other platforms', (
    tester,
  ) async {
    await tester.pumpWidget(message('Wait'));
    expect(find.text('Translate'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  test('review drafts retain protected spans in each separate cohort', () {
    final corpus = jsonDecode(
      File('test/fixtures/translation-cases.json').readAsStringSync(),
    );
    final ids = <String>{};
    void check(Map<String, dynamic> row, List<String> fields) {
      expect(ids.add(row['id']), isTrue);
      expect(row['check'], isNotEmpty);
      for (final field in fields) {
        final safe = ProtectedMessage.parse(row[field])!;
        expect(safe.restore(safe.masked), row[field], reason: row['id']);
      }
    }

    expect(corpus['pairs'], hasLength(50));
    expect(corpus['hinglish'], hasLength(50));
    for (final row in corpus['pairs']) {
      check(row, ['en', 'hi']);
    }
    final groups = <String>{};
    for (final row in corpus['hinglish']) {
      groups.add(row['group']);
      check(row, ['text']);
    }
    expect(groups, {
      'romanized',
      'mixed-script',
      'slang',
      'abbreviation',
      'emoji',
      'short',
    });
  });

  test('protect the port and full path of a link without a scheme', () {
    final safe = ProtectedMessage.parse(
      'Visit example.com:8080/watch/private',
    )!;
    expect(safe.masked, 'Visit ⟦1⟧');
    expect(safe.restore('देखें ⟦1⟧'), 'देखें example.com:8080/watch/private');
  });

  test('a spaced meridiem belongs to the protected time', () {
    for (final time in ['7:30 PM', '7:30\u202fAM', '7 pm']) {
      final safe = ProtectedMessage.parse('Meet at $time')!;
      expect(safe.masked, 'Meet at ⟦1⟧');
      expect(safe.restore('मिलें ⟦1⟧'), 'मिलें $time');
    }
  });

  test('flags, keycaps and joined emoji are indivisible', () {
    const original = 'Vote 🇮🇳 2️⃣ 👩🏽‍💻';
    final safe = ProtectedMessage.parse(original)!;
    expect(safe.masked, 'Vote ⟦1⟧ ⟦2⟧ ⟦3⟧');
    expect(safe.restore(safe.masked), original);
    expect(safe.restore('Vote ⟦2⟧ ⟦1⟧ ⟦3⟧'), isNull);
  });

  test('mask and reject damaged tokens', () {
    const original = 'Wait 01:23:45.5 at https://x.org/a?b=1 for ४ 🎉👩🏽‍💻';
    final safe = ProtectedMessage.parse(original)!;
    expect(safe.masked, isNot(contains('01')));
    expect(
      safe.restore(safe.masked.replaceFirst('Wait', 'रुकें')),
      original.replaceFirst('Wait', 'रुकें'),
    );
    for (final bad in [
      safe.masked.substring(0, safe.masked.length - 1),
      '${safe.masked}1',
      '${safe.masked}🎉',
      safe.masked + safe.masked,
      '',
    ]) {
      expect(safe.restore(bad), isNull);
    }
    for (final skip in [
      '🎉👩🏽‍💻',
      'https://x.org',
      '01:24',
      '\u0060foo()\u0060',
      'const x = 1;',
      'ABC123',
    ]) {
      expect(ProtectedMessage.parse(skip), isNull, reason: skip);
    }
  });
  testWidgets('adapter handles unsupported and malformed responses privately', (
    tester,
  ) async {
    const channel = MethodChannel('app.watchparty/translation');
    const adapter = NativeTranslation();
    const request = TranslationRequest(
      TranslationAction.check,
      TranslationDirection.englishToHindi,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => throw MissingPluginException(),
    );
    expect((await adapter.run(request)).status, TranslationStatus.unsupported);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.arguments, {'source': 'en', 'target': 'hi'});
      return {'status': 'ok'};
    });
    expect((await adapter.run(request)).status, TranslationStatus.failed);
  });
  testWidgets(
    'Translate is accessible, source can be corrected and only one job runs',
    (tester) async {
      final fake = Fake();
      Widget room(int revision) => MaterialApp(
        home: Scaffold(
          body: TranslationScope(
            revision: revision,
            blocked: false,
            engine: fake,
            child: const Column(
              children: [
                MessageTranslation(id: 'a', text: 'Wait'),
                MessageTranslation(id: 'b', text: 'Go'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpWidget(room(1));
      expect(fake.calls, isEmpty);
      expect(find.bySemanticsLabel('Translate'), findsNWidgets(2));
      await tester.tap(find.text('Translate').first);
      await tester.pump();
      await tester.tap(find.text('Hindi → English'));
      await tester.pump();
      expect(fake.calls.last.direction.source, 'hi');
      await tester.tap(find.text('Translate').last);
      await tester.pump();
      await tester.tap(find.text('English → Hindi'));
      await tester.pump();
      expect(fake.calls.length, 2);
      await tester.pumpWidget(room(2));
      expect(fake.cancelled, true);
      fake.pending.complete(
        const TranslationReply(TranslationStatus.ok, 'Later'),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Later'), findsNothing);
    },
  );

  testWidgets('pack actions require consent and never carry original text', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeTranslation.channel,
      (call) async {
        calls.add(call);
        return switch (call.method) {
          'check' => {'status': 'missing'},
          'download' => {'status': 'available'},
          'translate' => {'status': 'ok', 'text': 'रुकें ⟦1⟧'},
          'remove' => {'status': 'removed'},
          _ => {'status': 'failed'},
        };
      },
    );
    Widget room({bool blocked = false}) => MaterialApp(
      home: Scaffold(
        body: TranslationScope(
          engine: const NativeTranslation(),
          revision: (1, 'room'),
          blocked: blocked,
          child: const MessageTranslation(id: 'a', text: 'Wait 01:32'),
        ),
      ),
    );
    await tester.pumpWidget(room());
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('Translate');
    expect(calls, isEmpty);
    await tap('English → Hindi');
    expect(calls.map((call) => call.method), ['check']);
    await tap('Download on Wi-Fi (about 30 MB)');
    expect(calls.map((call) => call.method), [
      'check',
      'download',
      'translate',
    ]);
    expect(calls.first.arguments, {'source': 'en', 'target': 'hi'});
    expect(calls[1].arguments, calls.first.arguments);
    expect(calls.last.arguments['text'], 'Wait ⟦1⟧');
    expect(find.textContaining('रुकें 01:32'), findsOneWidget);
    expect(find.textContaining('Translated by Google'), findsOneWidget);
    await tap('Translate');
    await tap('Remove Hindi pack');
    expect(calls.last.method, 'remove');
    expect(find.text('Hindi pack removed.'), findsOneWidget);
    await tester.pumpWidget(room(blocked: true));
    await tester.pumpWidget(room());
    expect(find.textContaining('रुकें'), findsNothing);
    expect(find.text('Hindi pack removed.'), findsNothing);
  });

  testWidgets('late result after user cancellation is discarded', (
    tester,
  ) async {
    final fake = Fake();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TranslationScope(
            engine: fake,
            revision: 1,
            blocked: false,
            child: const MessageTranslation(id: 'a', text: 'रुकें'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Translate'));
    await tester.pump();
    await tester.tap(find.text('Hindi → English'));
    await tester.pump();
    await tester.tap(find.text('Cancel translation'));
    expect(fake.cancelled, isTrue);
    fake.pending.complete(const TranslationReply(TranslationStatus.ok, 'Wait'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Wait'), findsNothing);
    expect(find.text('Translation cancelled.'), findsOneWidget);
  });
}
