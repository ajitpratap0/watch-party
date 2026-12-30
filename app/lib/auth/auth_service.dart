import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../build_config.dart';

/// Firebase Auth for the app. The Worker trusts Firebase ID tokens, so the
/// app only ever sends `getIdToken()` (refreshed by Firebase before expiry).
class AuthService {
  AuthService({FirebaseAuth? auth}) : _auth = auth ?? FirebaseAuth.instance;

  final FirebaseAuth _auth;
  bool _googleReady = false;

  /// Web OAuth client of project watch-party-f3678 (public identifier), so
  /// Android gets an ID token Firebase accepts. Override with
  /// --dart-define=GOOGLE_SERVER_CLIENT_ID=... for another project.
  static const _serverClientId = String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
    defaultValue: androidBeta ? '' : '487069065014-ovd4m9d8b9pr14arru606jpm4ofhpoa2.apps.googleusercontent.com',
  );

  User? get user => _auth.currentUser;
  Stream<User?> get changes => _auth.authStateChanges();

  /// Like [changes], and also fires when the profile (name, linked
  /// providers) changes.
  Stream<User?> get userChanges => _auth.userChanges();

  /// Fresh ID token for the Worker; null when signed out.
  Future<String?> idToken() async => _auth.currentUser?.getIdToken();

  /// Guest: Firebase anonymous auth plus a display name.
  Future<void> signInAsGuest(String name) async {
    final cred = await _auth.signInAnonymously();
    await cred.user!.updateDisplayName(name);
  }

  /// Change the display name on the Firebase account (the Worker keeps its
  /// own copy, set through `ApiClient.setName`).
  Future<void> updateName(String name) async {
    await _auth.currentUser?.updateDisplayName(name);
    await _auth.currentUser?.reload();
    // The server copies the token's `name` claim on every call, so get a
    // token that already carries the new name.
    await _auth.currentUser?.getIdToken(true);
  }

  // Never let a missing beta client ID fall through to a native default.
  static bool get googleAvailable => !androidBeta;

  Future<void> signInWithGoogle() async {
    if (!googleAvailable) {
      throw UnsupportedError('Continue as a guest in the Android beta.');
    }
    final credential = await _googleCredential();
    // A guest who signs in with Google keeps their uid (and parties).
    final current = _auth.currentUser;
    if (current != null && current.isAnonymous) {
      await current.linkWithCredential(credential);
    } else {
      await _auth.signInWithCredential(credential);
    }
  }

  Future<OAuthCredential> _googleCredential() async {
    final google = GoogleSignIn.instance;
    if (!_googleReady) {
      await google.initialize(
        serverClientId: _serverClientId.isEmpty ? null : _serverClientId,
      );
      _googleReady = true;
    }
    final account = await google.authenticate();
    final idToken = account.authentication.idToken;
    if (idToken == null) throw StateError('Google returned no ID token');
    return GoogleAuthProvider.credential(idToken: idToken);
  }

  /// Runs before sign-out while the ID token still works (push unregister).
  /// Failures don't block signing out.
  Future<void> Function()? beforeSignOut;

  /// Deletes the account: [eraseData] clears the server, then Firebase drops
  /// the sign-in record. Google users confirm who they are first, because
  /// Firebase refuses to delete an account that signed in a while ago.
  ///
  /// Throws while nothing has been deleted, or when [eraseData] fails.
  /// Returns false if the data is gone but Firebase kept the sign-in record.
  Future<bool> deleteAccount(Future<void> Function() eraseData) async {
    final user = _auth.currentUser;
    if (user == null) throw StateError('not signed in');
    if (!user.isAnonymous) {
      await user.reauthenticateWithCredential(await _googleCredential());
    }
    await eraseData();
    try {
      await beforeSignOut?.call();
    } catch (_) {}
    var removed = true;
    try {
      await user.delete();
    } catch (_) {
      removed = false;
      // An old guest session can be refused. Take the name off what is left.
      try {
        await user.updateDisplayName(null);
      } catch (_) {}
    }
    if (_googleReady) {
      try {
        await GoogleSignIn.instance.disconnect();
      } catch (_) {}
    }
    await _auth.signOut();
    return removed;
  }

  Future<void> signOut() async {
    try {
      await beforeSignOut?.call();
    } catch (_) {}
    if (_googleReady) await GoogleSignIn.instance.signOut();
    await _auth.signOut();
  }
}
