/// One Android distribution with a fixed Worker, Firebase app and guest auth.
const androidBeta = bool.fromEnvironment('WP_ANDROID_BETA');
const betaOrigin = 'https://watch-party-beta.watchparty-f3678.workers.dev';

/// Where crash reports go. A Sentry client address like Firebase's client keys:
/// it can only submit reports, not read them. Build with an empty SENTRY_DSN to
/// leave crash reports out.
const sentryDsn = String.fromEnvironment(
  'SENTRY_DSN',
  defaultValue: 'https://5d3e0a2f170ca9b23308459caed69d59@o4511049507012608.ingest.de.sentry.io/4512696601935952',
);

/// Release configuration must be safe before any startup services are created.
/// Development keeps its existing emulator and local URL behavior.
bool isBuildConfigurationValid({
  required bool releaseMode,
  required String apiOrigin,
  required String invitationOrigin,
  required String authEmulator,
  bool beta = androidBeta,
  String googleServerClientId = const String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
  ),
}) {
  if (beta) {
    // No OAuth client is registered for this guest-only beta.
    return apiOrigin == betaOrigin &&
        invitationOrigin == betaOrigin &&
        authEmulator.isEmpty &&
        googleServerClientId.isEmpty;
  }
  if (_usesBetaHost(apiOrigin) || _usesBetaHost(invitationOrigin)) return false;
  return !releaseMode ||
      (authEmulator.isEmpty &&
          _isHttpsOrigin(apiOrigin) &&
          _isHttpsOrigin(invitationOrigin));
}

bool _usesBetaHost(String value) {
  // A different port, scheme or DNS root dot still targets the same Worker.
  final host = Uri.tryParse(value.trim())?.host.toLowerCase();
  return host?.replaceFirst(RegExp(r'\.+$'), '') == Uri.parse(betaOrigin).host;
}

bool _isHttpsOrigin(String value) {
  // Check the original shape too: Uri parsing can normalize path segments,
  // empty user info and backslashes, hiding an invalid configured origin.
  final origin = RegExp(
    r'^https://[^/?#@\\\s]+/?$',
    caseSensitive: false,
  ).firstMatch(value);
  if (origin == null || origin.end != value.length) {
    return false;
  }
  try {
    final uri = Uri.parse(value);
    return uri.scheme == 'https' &&
        uri.hasAuthority &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        (uri.path.isEmpty || uri.path == '/') &&
        (!uri.hasPort || (uri.port > 0 && uri.port <= 65535));
  } on FormatException {
    return false;
  }
}
