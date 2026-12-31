import 'package:flutter/foundation.dart';

/// How the app names itself to YouTube. YouTube requires embedded players to
/// send `https://` plus the store's app ID, in lower case, as the referrer:
/// https://developers.google.com/youtube/terms/required-minimum-functionality
///
/// The WebView treats this as the page's address and may contact it, so it
/// must never be a real domain that we don't own.
String get youtubeOrigin => defaultTargetPlatform == TargetPlatform.iOS
    ? 'https://app.watchparty.watchparty'
    : 'https://app.watchparty.watch_party';
