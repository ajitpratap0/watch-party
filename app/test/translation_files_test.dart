import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _read(File file) =>
    jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;

Set<String> _keys(Map<String, dynamic> arb) =>
    arb.keys.where((key) => !key.startsWith('@')).toSet();

/// The values a message fills in, whatever order the language puts them in.
Set<String> _placeholders(String message) =>
    RegExp(r'\{(\w+)[,}]')
        .allMatches(message)
        .map((match) => match[1]!)
        .toSet();

void main() {
  test('every language has every message, with the same values filled in', () {
    final english = _read(File('lib/l10n/app_en.arb'));
    final files = Directory('lib/l10n')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.arb'));
    expect(files, isNotEmpty);
    for (final file in files) {
      final arb = _read(file);
      expect(_keys(arb), _keys(english), reason: file.path);
      for (final key in _keys(english)) {
        final names =
            (english['@$key'] as Map?)?['placeholders'] as Map? ?? const {};
        for (final name in names.keys) {
          expect(
            _placeholders(arb[key] as String),
            contains(name),
            reason: '${file.path}: $key',
          );
        }
        expect((arb[key] as String).trim(), isNotEmpty, reason: key);
      }
    }
  });

  test('screens take their text from the translation files', () {
    // Names of services and technical rows stay in English.
    const allowed = {'Yapcorn', 'Netflix'};
    final literal = RegExp(
      r"(?:\bText\(|(?:label|tooltip|hintText|labelText|title|subtitle|"
      r"semanticsLabel|semanticLabel|message):)\s*'([A-Z][a-z]+[^'$]*)'",
    );
    final found = [
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File &&
            file.path.endsWith('.dart') &&
            !file.path.contains('l10n') &&
            // Shown before the app can start.
            !file.path.endsWith('lib/main.dart'))
          for (final match in literal.allMatches(file.readAsStringSync()))
            if (!allowed.contains(match[1])) '${file.path}: ${match[1]}',
    ];
    expect(found, isEmpty);
  });
}
