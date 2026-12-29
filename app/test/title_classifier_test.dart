import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/title_classifier.dart';

void main() {
  // Held out from the synthetic training set, including examples where
  // extracting the right span matters as much as the accept/reject decision.
  const titles = {
    'Watch Midnight Train on Netflix': 'Midnight Train',
    'Check out “Silent Lake” on Netflix!': 'Silent Lake',
    'Midnight Train - YouTube': 'Midnight Train',
    '  Midnight Train  ': 'Midnight Train',
    '“Between the Waves”': 'Between the Waves',
    'Watch द लॉस्ट सिटी on Netflix!': 'द लॉस्ट सिटी',
    '東京物語 – YouTube': '東京物語',
    'Check out "Été à Paris" on Netflix.': 'Été à Paris',
    'Watch A Tale of Two Suns: Part 2 on Netflix': 'A Tale of Two Suns: Part 2',
    '  \nThe Forest Floor | YouTube\n': 'The Forest Floor',
    'a quiet afternoon - YouTube': 'a quiet afternoon',
    'Watch Dogs - YouTube': 'Watch Dogs',
    'Watch Planet 🌎 on Netflix': 'Planet 🌎',
    'The Lost Compass\r\nNetflix': 'The Lost Compass',
    'Nightfall': 'Nightfall',
  };
  const refuse = [
    '',
    '  ',
    'Netflix',
    'Watch on Netflix',
    'Check this out!',
    'Check out this video on YouTube!',
    'Watch this on Netflix',
    'Is anyone ready?',
    'meet me at the cinema',
    'Are You Free Tonight',
    'Hey Ajit',
    'Call Mom',
    'Please Read',
    'My Address',
    'Hey, I think you should watch Midnight Train on Netflix',
    'Watch My Password on Netflix',
    'secret: apple',
    'PIN 9012',
    'Watch 123456 on Netflix',
    'Call +91 98765 43210',
    'name@example.com',
    'https://example.org/path',
    'Watch foo.example on Netflix',
    'Midnight Train\nSilent Lake',
    'Watch Sky on Netflix\nmeet at nine',
    '“Sky” or “Forest”',
    'Watch Sun on Netflix or Watch Moon on Netflix',
    'Sky - YouTube | Netflix',
    'Watch “Missing End on Netflix',
    'Train\u202eNews',
    'Watch Sky\u0000 on Netflix',
    '🚀🚀',
    'Watch <script> on Netflix',
    'Train\u200BNews',
    'JOIN1234',
    'ABCDEFGH',
    'Watch abcd2345 on Netflix',
    'Watch this series on Netflix!',
    'Watch Game\uD800 on Netflix',
    'Meet At 8 - YouTube',
    'Watch Midnight Train on Netflix! Watch Silent Lake on Netflix!',
    'Watch Refresh Token on Netflix',
  ];

  test('extracts the expected title without rewriting its characters', () {
    for (final entry in titles.entries) {
      expect(suggestedTitle(entry.key), entry.value, reason: entry.key);
    }
  });

  test('abstains on ambiguous, private, unsafe or conversational input', () {
    for (final value in refuse) {
      expect(suggestedTitle(value), isNull, reason: value);
    }
  });

  test('rejects too long inputs and never truncates a title', () {
    final title = 'A${'b' * 99}';
    expect(suggestedTitle('Watch $title on Netflix'), title);
    expect(suggestedTitle('Watch ${title}c on Netflix'), isNull);
    expect(suggestedTitle('${' ' * 10000}$title'), isNull);
  });
}
