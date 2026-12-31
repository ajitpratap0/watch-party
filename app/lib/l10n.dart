import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';

import 'l10n/app_text.dart';

export 'l10n/app_text.dart';

/// Text for code that has no [BuildContext]: errors, notifications and labels.
/// It works before the app has started, as for a notification in the background.
/// It follows the phone's language in the same way as [AppTextContext.text].
AppText get appText => lookupAppText(
  basicLocaleListResolution(
    PlatformDispatcher.instance.locales,
    AppText.supportedLocales,
  ),
);

extension AppTextContext on BuildContext {
  /// Text for a widget, rebuilt when the phone's language changes.
  AppText get text => Localizations.of<AppText>(this, AppText) ?? appText;
}
