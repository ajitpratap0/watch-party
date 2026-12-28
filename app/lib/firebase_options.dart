// Keep the isolated beta registration separate when regenerating production options.
// These values are public identifiers, not secrets.
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;

import 'build_config.dart';

class DefaultFirebaseOptions {
  static const betaAndroid = FirebaseOptions(
    apiKey: String.fromEnvironment('WP_BETA_FIREBASE_API_KEY'),
    appId: '1:330479406942:android:ffdd9eb90c5537cbd9c9cf',
    messagingSenderId: '330479406942',
    projectId: 'watch-party-beta-f3678',
  );

  // Android can reuse a native default app. Firebase Core's own comparison
  // does not check project, sender or app ID against the Dart options.
  static bool matchesBeta(
    FirebaseOptions options, {
    FirebaseOptions expected = betaAndroid,
  }) =>
      expected.apiKey.trim().isNotEmpty &&
      expected.apiKey.trim() == expected.apiKey &&
      options.apiKey == expected.apiKey &&
      options.projectId == expected.projectId &&
      options.appId.isNotEmpty &&
      options.appId == expected.appId &&
      options.messagingSenderId.isNotEmpty &&
      options.messagingSenderId == expected.messagingSenderId;

  static FirebaseOptions get currentPlatform => switch (defaultTargetPlatform) {
    TargetPlatform.android when androidBeta => betaAndroid,
    _ when androidBeta => throw UnsupportedError(
      'The beta runs on Android only',
    ),
    TargetPlatform.android => android,
    TargetPlatform.iOS => ios,
    _ => throw UnsupportedError('Watch Party runs on Android and iOS'),
  };

  static const android = FirebaseOptions(
    apiKey: 'AIzaSyC2PbYEwnG9k5qTQcx7xchFsbv-7J3xjbg',
    appId: '1:487069065014:android:b0a61ad39cc3911d86dd97',
    messagingSenderId: '487069065014',
    projectId: 'watch-party-f3678',
  );

  static const ios = FirebaseOptions(
    apiKey: 'AIzaSyAoSAw8IfbhEfqBCZMnqXjB_BOYynrpjBg',
    appId: '1:487069065014:ios:3aa6a0d992df757c86dd97',
    messagingSenderId: '487069065014',
    projectId: 'watch-party-f3678',
    iosClientId: '487069065014-aptkkhi1i0f07an3qfee2f3ks0dq3cvo.apps.googleusercontent.com',
    iosBundleId: 'app.watchparty.watchParty',
  );
}
