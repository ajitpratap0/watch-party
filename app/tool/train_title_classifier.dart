// From app/ run dart tool/train_title_classifier.dart.
// Only synthetic examples. No user text, network, third-party dependencies or randomness.
import 'dart:io';
import 'dart:math' show exp;

import 'package:watch_party/party/src/title_candidate.dart';

void main() {
  const titles = [
    'Amber City',
    'Glass',
    'The Port of Dreams',
    'Northern Echo',
    'Silver Dawn',
    'Lost in Space',
    'Red Moon',
    'The Winter Path',
  ];
  const contextual = [
    'the last ship',
    'दूर का सफर',
    '夏の空',
    'marble hill',
    'Beyond the sea',
    'the road that winds around the old tree',
  ];
  const chat = [
    'Please Wait',
    'Join Us',
    'Hey There',
    'Call Home',
    'My Schedule',
    'Can We Start',
    'Meet Me Here',
    'Thanks For Coming',
    'Send Now',
    'Are You Ready',
    'Check Your Messages',
    'I have to go',
  ];
  final samples = <String, int>{
    for (final title in titles) title: 1,
    for (final title in [...titles, ...contextual]) ...{
      'Watch $title on Netflix': 1,
      '$title - YouTube': 1,
      '“$title”': 1,
    },
    for (final phrase in chat) ...{
      phrase: 0,
      'Watch $phrase on Netflix': 0,
      '“$phrase”': 0,
    },
    for (final phrase in [
      'waiting',
      'see later',
      'got it',
      'that looks fine',
      'almost ready',
      'some other day',
      'time to leave',
      'glad to hear that',
      'That was great',
      'Ok then',
      'Good morning',
      'all set',
      'not now',
      'the party already started a few minutes ago',
      'It Was Good To See Everybody Again',
    ])
      phrase: 0,
  };
  final rows = [
    for (final entry in samples.entries)
      (titleCandidate(entry.key)!.features, entry.value),
  ];
  // Regularized logistic regression by full-batch gradient descent.
  final weights = List.filled(rows.first.$1.length, 0.0);
  for (var step = 0; step < 1500; step++) {
    final gradient = weights.map((w) => 0.1 * w).toList();
    for (final (x, y) in rows) {
      var z = 0.0;
      for (var i = 0; i < x.length; i++) {
        z += x[i] * weights[i];
      }
      final error = 1 / (1 + exp(-z)) - y;
      for (var i = 0; i < x.length; i++) {
        gradient[i] += error * x[i];
      }
    }
    for (var i = 0; i < weights.length; i++) {
      weights[i] -= gradient[i] / rows.length;
    }
  }
  stdout.writeln(
    'const _weights = [${weights.map((w) => w.toStringAsFixed(6)).join(', ')}];',
  );
}
