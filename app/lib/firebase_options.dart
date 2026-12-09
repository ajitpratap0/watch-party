// Firebase app config for project watch-party-f3678.
// Regenerate with `flutterfire configure --project=watch-party-f3678`.
// These values are public identifiers, not secrets.
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform => switch (defaultTargetPlatform) {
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
