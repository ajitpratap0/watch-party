# Single-message translation experiment

Only debug builds with `--dart-define=WP_TRANSLATION=true` expose Translate.
Remove the define and rebuild to roll back. Android uses the same define to
include the debug-only source set and ML Kit dependency. Recheck the resolved
dependency graph and packaged manifest after changing build options.

## User flow and data

Choose **Translate** under one message. Pick **English → Hindi** or **Hindi →
English** manually. The app ignores protected spans and skips messages with
letters outside the Latin and Devanagari scripts. Script alone cannot tell
English from Romanized Hindi or distinguish other languages written in those
scripts. Neither direction is preselected. No language detector runs.
For short, mixed or uncertain messages, **Keep original** closes the controls
and forgets that message’s cached result. Reopen Translate to correct a
direction. A translation appears below the original. The original remains
visible on refusal, busy, missing, unsupported, offline, low storage,
cancellation or damaged output.

**Manage language packs** checks a selected direction on this device. Its
checks, downloads and removal requests never send the message to the provider
or trigger translation. In the regular translation flow, accepting a missing
pack download continues the requested translation. Android shares the Hindi
pack across directions. Removing it clears the room’s cached translations
for both directions, even if cancellation leaves the final pack state
uncertain. On iOS the system manages removal. Recheck the pair after changes.
No preference is attached to the account or used to choose the recap language.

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

## Language review and direction decisions

The [fictional review draft](../app/test/fixtures/translation-cases.json)
contains 50 paired messages and a separate 50-message mixed set. H01–H10
are the original mixed seeds. H11–H50 are additional drafts. Each mixed row
has a primary group for reporting. A row may exercise several phenomena.
These drafts have no independent review or measured results.

1. Ask bilingual participants which source and target directions they
   need. Collect aggregate counts and synthetic examples only. Have
   independent bilingual reviewers revise ambiguous references and verify
   each meaning check before testing. Keep intentionally ambiguous short
   replies ambiguous. Demand remains unknown.
2. On each approved provider and device, test T01–T50 in both directions.
   Hide references from the translator. Rate the output against the source
   and intended meaning. Record negation, roles, times, and numbers that
   change meaning as critical failures. Check exact preservation of
   protected spans. Measure offline use with installed packs, refusal,
   low storage, removal and fresh checks after removal. Report warm p95
   separately from the first use and pack download.
3. Repeat independently for H01–H50. Break out Romanized Hindi, mixed
   scripts, slang, abbreviations, emoji and short replies. Test a misleading
   manual choice followed by a correction. Keep these results separate
   from the paired trials. Mixed-language support remains experimental.
4. For each future non-English pair, prepare a new 50-example set and
   evaluate each direction end to end, including any English pivot. Require
   the same quality, offline, latency, storage and SDK privacy checks.
   No additional pair has been selected or enabled.

| Provider | English → Hindi | Hindi → English | Mixed input |
| --- | --- | --- | --- |
| Android ML Kit | Unverified | Unverified | Unverified |
| Apple Translation | Unverified | Unverified | Unverified |

The coordinator approves each provider and direction separately after the
gates above pass. Neither direction is enabled in release builds.
To withdraw one debug candidate, remove only its entry from the relevant
provider list in `TranslationDirection.candidates` and rebuild. Both the
picker and native adapter use that list. Recheck the reverse direction
independently. Removing the experiment define switches off the whole pilot.
