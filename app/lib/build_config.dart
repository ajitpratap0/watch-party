/// Release configuration must be safe before any startup services are created.
/// Development keeps its existing emulator and local URL behavior.
bool isBuildConfigurationValid({
  required bool releaseMode,
  required String apiOrigin,
  required String invitationOrigin,
  required String authEmulator,
}) =>
    !releaseMode ||
    (authEmulator.isEmpty &&
        _isHttpsOrigin(apiOrigin) &&
        _isHttpsOrigin(invitationOrigin));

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
