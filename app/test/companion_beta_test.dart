import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/apps/companion.dart';

void main() {
  final netflix = CompanionApp.forAppId('netflix')!;
  final prime = CompanionApp.forAppId('prime')!;

  test('pasted links resolve complete title IDs on provider hosts', () {
    for (final link in [
      'https://evilnetflix.com/title/80100172',
      'https://evil.example/netflix.com/title/80100172',
      'https://evil.example/?next=https://netflix.com/title/80100172',
      'https://netflix.com/title/8010017212345',
      'https://netflix.com/title/80100172suffix',
    ]) {
      expect(netflix.refFromLink(link), isNull, reason: link);
      expect(netflix.mediaIdFor(link: link, nowMs: 42), 'nf:q-16');
    }
    for (final link in [
      'https://fakeprimevideo.com/detail/0QK1TABCDEFGH',
      'https://amazon.com.evil.example/dp/0QK1TABCDEFGH',
      'https://primevideo.com/detail/${'A' * 41}',
      'https://primevideo.com/detail/0QK1TABCDEFGH-extra',
    ]) {
      expect(prime.refFromLink(link), isNull, reason: link);
    }
  });

  test('provider links accept scheme-less input, locales and host case', () {
    expect(
      netflix.refFromLink('NETFLIX.COM/in/title/80100172?track=1'),
      '80100172',
    );
    expect(
      netflix.refFromLink('https://www.netflix.com/watch/81231974/'),
      '81231974',
    );
    expect(
      prime.refFromLink('primevideo.com/detail/0QK1TABCDEFGH'),
      '0QK1TABCDEFGH',
    );
    expect(
      prime.refFromLink('https://www.amazon.co.uk/gp/video/detail/B012345678'),
      'B012345678',
    );
    expect(
      prime.refFromLink('https://www.amazon.in/dp/B012345678'),
      'B012345678',
    );
  });
}
