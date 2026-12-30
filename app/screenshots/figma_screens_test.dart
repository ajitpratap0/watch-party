// Renders every Figma screen to screenshots/out/<name>.png with the real
// SyncRoom fonts, for comparing against the Figma frames by eye.
//
//   flutter test screenshots --update-goldens
//
// Not part of CI: font rendering differs between machines.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/harness.dart';
import '../test/support/screens.dart';

Future<void> _loadFonts() async {
  final fonts = {
    'Outfit': ['Medium', 'SemiBold', 'Bold'],
    'NunitoSans': ['Regular', 'Medium', 'Bold'],
    'RobotoMono': ['Medium'],
  };
  for (final MapEntry(key: family, value: weights) in fonts.entries) {
    final loader = FontLoader(family);
    for (final w in weights) {
      loader.addFont(rootBundle.load('assets/fonts/$family-$w.ttf'));
    }
    await loader.load();
  }
  // Reactions are emoji, drawn by the phone's own font.
  final emoji = File('/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf');
  if (emoji.existsSync()) {
    await (FontLoader(
          'Noto Color Emoji',
        )..addFont(Future.value(ByteData.sublistView(emoji.readAsBytesSync()))))
        .load();
  }
  // Material icons ship with the Flutter SDK.
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '/opt/fl/flutter';
  final icons = File(
    '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  final loader = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
  await loader.load();
}

void main() {
  setUpAll(_loadFonts);
  for (final MapEntry(key: name, value: build) in figmaScreens().entries) {
    testWidgets(name, (tester) async {
      tester.view.physicalSize = phone * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      // Decode the artwork before advancing the entrance animation. Otherwise
      // the golden can capture a placeholder on a cold image cache.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      final context = tester.element(find.byType(ScaffoldMessenger).first);
      await tester.runAsync(() async {
        for (final asset in [
          'rooftop-cinema.jpg',
          'yapcorn-mark.png',
          'train.webp',
          'friends-night.webp',
        ]) {
          await precacheImage(AssetImage('assets/images/$asset'), context);
        }
      });
      await tester.pumpWidget(RepaintBoundary(child: await build()));
      await tester.pump(const Duration(milliseconds: 760));
      await expectLater(
        find.byType(RepaintBoundary).first,
        matchesGoldenFile('out/$name.png'),
      );
    });
  }
}
