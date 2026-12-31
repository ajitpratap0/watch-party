import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/firebase_options.dart';

String read(String path) => File(path).readAsStringSync();

void main() {
  const main = 'android/app/src/main';
  final manifest = read('$main/AndroidManifest.xml')
      .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
  final application = manifest
      .split('<application')
      .last
      .split('</application>')
      .first;

  test('Android telemetry starts disabled and excludes ads and screen views', () {
    for (final key in [
      'firebase_analytics_collection_enabled',
      'io.sentry.auto-init',
      'google_analytics_automatic_screen_reporting_enabled',
      'google_analytics_adid_collection_enabled',
      'google_analytics_default_allow_analytics_storage',
      'google_analytics_default_allow_ad_storage',
      'google_analytics_default_allow_ad_user_data',
      'google_analytics_default_allow_ad_personalization_signals',
    ]) {
      expect(
        application,
        matches(
          RegExp(
            '<meta-data\\s+android:name="$key"\\s+android:value="false"\\s*/>',
          ),
        ),
        reason: key,
      );
    }
    for (final permission in [
      'com.google.android.gms.permission.AD_ID',
      'android.permission.ACCESS_ADSERVICES_AD_ID',
      'android.permission.ACCESS_ADSERVICES_ATTRIBUTION',
    ]) {
      expect(
        manifest,
        matches(
          RegExp(
            '<uses-permission\\s+android:name="${RegExp.escape(permission)}"\\s+tools:node="remove"',
          ),
        ),
        reason: permission,
      );
    }
  });

  test(
    'Android Analytics ID matches Dart without pre-initializing Firebase',
    () {
      expect(
        application,
        matches(
          RegExp(
            r'<provider\s+android:name="com\.google\.firebase\.provider\.FirebaseInitProvider"\s+tools:node="remove"',
          ),
        ),
      );
      // No shared default that could leak a production ID into the beta.
      expect(File('$main/res/values/firebase.xml').existsSync(), isFalse);
      for (final (source, options) in [
        ('production', DefaultFirebaseOptions.android),
        ('beta', DefaultFirebaseOptions.betaAndroid),
      ]) {
        final xml = read('android/app/src/$source/res/values/firebase.xml');
        final appIds = RegExp(
          r'<string\s+name="google_app_id"[^>]*>([^<]+)</string>',
        ).allMatches(xml).map((match) => match.group(1));
        expect(appIds, [options.appId], reason: source);
      }
      expect(
        DefaultFirebaseOptions.betaAndroid.appId,
        isNot(DefaultFirebaseOptions.android.appId),
      );
    },
  );

  test('no build plugin uploads files or instruments requests', () {
    final gradle = read('android/app/build.gradle.kts')
        .replaceAll(RegExp(r'//.*'), '');
    for (final plugin in [
      'com.google.firebase.crashlytics',
      'com.google.firebase.firebase-perf',
      'com.google.gms.google-services',
      'io.sentry.android.gradle',
    ]) {
      expect(gradle, isNot(contains(plugin)));
    }
  });

  test('iOS diagnostics stay disabled pending signed validation', () {
    final plist = read('ios/Runner/Info.plist')
        .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
    for (final entry in {
      'FIREBASE_ANALYTICS_COLLECTION_DEACTIVATED': true,
      'FirebaseAutomaticScreenReportingEnabled': false,
      'GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED': false,
      'GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_PERSONALIZATION_SIGNALS': false,
    }.entries) {
      expect(
        plist,
        matches(RegExp('<key>${entry.key}</key>\\s*<${entry.value}\\s*/>')),
        reason: entry.key,
      );
    }
  });
}
