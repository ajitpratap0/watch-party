import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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

void main() {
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
    const request = TranslationRequest(TranslationAction.check, 'en');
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
      expect(fake.calls.last.source, 'hi');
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
