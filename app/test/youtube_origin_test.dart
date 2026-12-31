import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/youtube_origin.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('YouTube is told the Android app ID', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final id = Uri.parse(youtubeOrigin).host;
    expect(youtubeOrigin, 'https://$id');
    expect(
      File('android/app/build.gradle.kts').readAsStringSync(),
      contains('else "$id"'),
    );
  });

  test('YouTube is told the iOS bundle ID in lower case', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final id = Uri.parse(youtubeOrigin).host;
    expect(youtubeOrigin, 'https://$id');
    expect(
      File('ios/Runner.xcodeproj/project.pbxproj')
          .readAsStringSync()
          .toLowerCase(),
      contains('product_bundle_identifier = $id;'),
    );
  });
}
