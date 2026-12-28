# Private dictation experiment

Add **--dart-define=WP_DICTATION=true** only to debug builds. Omit it to
return to the ordinary composer. Dictation is off by default and adds no
server operation.

Tap **Dictate draft** with chat connected and voice off. Grant microphone
access only if desired. Tap again after a permission interruption.
The red stop control cancels dictation. Review and edit the final text, then
use **Send** or the keyboard Send action. Speech alone never sends.
Dictation appends to unchanged text. If the combined draft would exceed
500 UTF-16 code units, the original stays intact.

Android uses the [on-device recognizer](https://developer.android.com/reference/android/speech/SpeechRecognizer)
and requires an exact match for the system locale in
[installed on-device languages](https://developer.android.com/reference/android/speech/RecognitionSupport#getInstalledOnDeviceLanguages()).
That check requires API 33. Android 31–32 supports an on-device recognizer
but cannot verify the installed language before capture. Use the keyboard on
those versions, older systems and unsupported devices. No automatic language
download or general recognizer fallback is allowed. The debug-only speech
service query merges with the translation overlay. The existing voice
microphone permission also covers dictation.

On iOS 26 and later, the debug app checks the device's
[SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber)
support and installed locales before requesting the microphone. The
[SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer)
receives short-lived microphone buffers. The first final utterance or eight
seconds of input ends capture. Failed conversion, queue overflow, backgrounding
and audio interruptions discard the draft. No fallback recognizer or asset
installation is requested. Older iOS versions retain keyboard entry.

Dictation and translation share one foreground slot. Android also keeps a
native slot until an outstanding ML Kit task actually completes, even when
the viewer has already closed the translation UI.

Voice reserves the microphone before joining and retains it through mute,
reconnect and cleanup. A join during dictation cancels the request and waits
for release. Android destroys the recognizer and checks for active recordings
before acknowledging release. Stop any competing recording and tap **Retry
microphone release**. This rechecks availability without starting capture.
If the recognizer itself could not be destroyed, restart the test app before
retrying. The app supplies no player stream, voice tracks or files as speech
input. Sound reaching the physical microphone still needs device testing.

## Checks

From the app directory run the focused suite with the feature on, then repeat
without the define. Use the Android debug unit test task with the same build
defines to include locale and microphone release tests.

    flutter test --dart-define=WP_DICTATION=true test/voice_test.dart test/voice_reconnect_test.dart test/voice_timing_test.dart test/room_input_test.dart test/account_room_lifecycle_test.dart

Before any rollout, compare with ordinary keyboard dictation on the same
device using synthetic text. Record time to an accurate edited draft,
correction count and permission prompts. Repeat with speaker and headphones,
then interrupt with device lock, room change, network loss, a call and rapid
voice join/cancel. Confirm the system recording indicator clears, voice
waits for release, playback continues unchanged, no stale text appears,
and nothing is sent before Send. Test offline recognition and independently
inspect network behavior for speech uploads. Do not retain recordings,
transcripts, room details or raw traces. Any unintended capture, upload,
message, playback pause or uncertain release blocks rollout.
