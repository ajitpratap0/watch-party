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

  // TODO(firebase): fill in once the Android and iOS apps are registered.
  static const android = FirebaseOptions(
    apiKey: 'PENDING',
    appId: 'PENDING',
    messagingSenderId: 'PENDING',
    projectId: 'watch-party-f3678',
  );

  static const ios = FirebaseOptions(
    apiKey: 'PENDING',
    appId: 'PENDING',
    messagingSenderId: 'PENDING',
    projectId: 'watch-party-f3678',
    iosBundleId: 'app.watchparty.watchParty',
  );
}
