import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../l10n.dart';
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
        return appText.accountErrorCheckYourConnectionAndTry;
      case 'too-many-requests':
        return appText.accountErrorTooManyAttemptsPleaseWait;
      case 'credential-already-in-use':
      case 'account-exists-with-different-credential':
        return appText.accountErrorThatGoogleAccountIsAlready;
      case 'user-mismatch':
        return appText.accountErrorChooseTheGoogleAccountYoure;
      case 'requires-recent-login':
        return appText.accountErrorPleaseSignInAgainTo;
    }
  }
  if (error is ApiTimeoutException) {
    return appText.accountErrorCheckYourConnectionAndTry;
  }
  return appText.accountErrorSomethingWentWrongPleaseTry;
}
