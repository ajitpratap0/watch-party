import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../api/api_client.dart';

/// Safe feedback for account operations. A dismissed picker needs no error.
String? accountFeedback(Object error) {
  if (error is GoogleSignInException &&
      error.code == GoogleSignInExceptionCode.canceled) {
    return null;
  }
  if (error is FirebaseAuthException) {
    switch (error.code) {
      case 'network-request-failed':
        return 'Check your connection and try again.';
      case 'too-many-requests':
        return 'Too many attempts. Please wait and try again.';
      case 'credential-already-in-use':
      case 'account-exists-with-different-credential':
        return 'That Google account is already linked to another account.';
      case 'user-mismatch':
        return 'Choose the Google account you’re signed in with.';
      case 'requires-recent-login':
        return 'Please sign in again to continue.';
    }
  }
  if (error is ApiTimeoutException) {
    return 'Check your connection and try again.';
  }
  return 'Something went wrong. Please try again.';
}
