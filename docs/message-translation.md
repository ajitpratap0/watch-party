# Single-message translation experiment

Only debug builds with `--dart-define=WP_TRANSLATION=true` expose Translate.
Remove the define and rebuild to roll back. Android uses the same define to
include the debug-only source set and ML Kit dependency. Recheck the resolved
dependency graph and packaged manifest after changing build options.

## User flow and data

Choose Translate under one message, then choose English → Hindi or Hindi →
English. The initial order uses a script hint, which can be wrong for
Romanized Hindi and mixed text. No translation or language detection model
runs on arrival. Only the selected bubble displays translated text below the
original. The original stays visible on declined consent, busy, missing,
unsupported, offline, low storage, cancellation or damaged output.

The phone performs translation. Room chat still uses normal room networking.
The app adds no cloud translation, analytics, error reporting or storage path.
The native channel receives the language pair and, only for translation,
the selected text with protected spans masked. The Dart validator re-masks
restored text and checks exact token values and ordering. It conservatively
rejects ambiguous input and output. Code recognition is heuristic.
Session memory holds up to 200 results scoped to room revision, message
identity, original and direction. A scope change drops the cache. The
widget also discards late work when a bubble leaves the tree. Cancellation
cannot guarantee a platform-managed download stops.

## Native gates

* On iOS 18+, check [Apple language availability](https://developer.apple.com/documentation/translation/languageavailability/status).
  Installed pairs can translate. Supported pairs require an explicit
  foreground request to [prepare translation](https://developer.apple.com/documentation/translation/translationsession/preparetranslation())
  and system consent. Unsupported pairs and iOS 15–17 keep the original.
  Check actual Hindi support on each OS. Preserve Flutter registration.
* On Android, the pinned Flutter SDK sets minSdk 24. Verify the merged
  minimum remains at least 23 for [ML Kit translation](https://developers.google.com/ml-kit/language/translation/android)
  17.0.3. The English model is built in. A separate action requests the Hindi
  pack (about 30 MB) over validated Wi-Fi. Remove Hindi pack deletes it
  locally. Close clients after each task or cancellation. Verify the
  [attribution terms](https://developers.google.com/ml-kit/language/translation/translation-terms)
  and [Google Cloud attribution](https://cloud.google.com/translate/attribution)
  before distribution. The prototype labels the result “Translated by Google”.
  Confirm required branding, placement and accessibility on devices.
* Treat Apple and Google usage metadata as a privacy review item independent
  of text processing and app diagnostics consent. Review
  [ML Kit disclosure](https://developers.google.com/ml-kit/android-data-disclosure)
  and Apple Translation privacy disclosures for the SDK and OS in use.
  Disclose provider, network, download, storage and metadata behavior before
  consent. Check removal, withdrawal and persistence across account changes.
  Android removes the ML Kit startup provider in experiment builds and
  initializes on the first explicit action. Check merged providers,
  transitive SDKs and pre-Dart startup on both variants. Verify no ML Kit
  classes or providers in ordinary builds. If initialization violates the
  privacy boundary, exclude the dependency and keep the experiment off.

## Qualification remains open

Use synthetic messages and approved test devices. Verify native builds,
system consent and refusal, installed and unavailable pairs, offline,
low storage, pack removal, thermal pressure, foreground loss, account and
room replacement, playback recovery, text entry, stale callbacks, invite
notifications and Flutter registration. Check TalkBack, VoiceOver, large
text, keyboard actions and the original remaining readable. Confirm the
translated bubble alone changes and no message, identifiers or translated
text enter diagnostics. Measure cold startup separately from warm response.

For each direction, require bilingual review of at least 45 useful results
in 50 representative trials, zero critical reversals and warm p95 below one
second. Include negation, timing, numbers, URLs, emoji, slang, code-switching
and source correction. Verify protected tokens exactly. Retain aggregate
counts and timings only. No device, privacy, model quality or latency gate
is satisfied by mocked Flutter tests.
