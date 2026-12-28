# Guest seek lead experiment

**Decision — inconclusive.** No later sessions or held-out phones have been measured. Coverage is 0 sessions and 0 phones. Valid fraction, median and p95 absolute errors, and uncertainty intervals are unavailable. Keep the 250 ms correction threshold and 100 ms lead. The existing 600-sample drift gate remains independent.

## Observe an authorized test run

Use a debug test build with `--dart-define=WP_SEEK_TRACE=true`. Omit the define to disable it. Profile and release builds cannot enable it. Inspect `PlayerSync.trace.summary` in memory during the run. Each player retains at most 64 finalized rows and one pending command. Only share aggregate counts and errors. The trace has no export, persistent storage, account, room, title, phone identifier, or telemetry.

For an automatic playing guest seek on the same title, record local command time, applied lead and best round trip in milliseconds. Reuse the first playing position read started after the usual settling window. Record completion time and simultaneous room estimate and local position in milliseconds. No extra reads, seeks or outgoing commands are scheduled. Skip labels for buffering or interrupted playback, competing seeks, changed playback or media, handover, failed commands, clock reset or stale calibration (15 seconds since the last valid sample), and outcomes outside five seconds. Inspect exclusion counts by reason in `trace.rows`. Finalized rows alone form the denominator.

Signed landing error is local minus room. Target lead is applied lead minus that error. A guest 80 ms ahead after a 100 ms lead implies 20 ms. A guest 80 ms behind implies 180 ms. This assumes an additive response and cannot prove the effect of changing the command.

## Compare predictions

At command time, freeze the fixed 100 ms baseline, rolling median target, and least-squares line predicting target from pre-seek round trip. Use the latest 16 valid prior rows still retained. Both estimates fall back to 100 ms below six prior labels, and the line also falls back at zero feature variance. Bound predictions to 0–250 ms. Score absolute prediction minus target on identical valid rows including cold starts.

The synthetic two-label report test has 2/3 valid, with 20 ms median and 30 ms nearest-rank p95 for each cold predictor. This checks arithmetic only. The synthetic race tests verify exclusions, command targets and independent release sampling.

Freeze these choices before collecting new evidence. Reserve later whole sessions and separate unseen phones for evaluation. Start each session cold and predict chronologically before learning each outcome. Never randomly split adjacent corrections. Record valid/total, reasons, fallback counts and paired median and p95 absolute errors per phone and split. Use non-overlapping windows to avoid counting retained rows twice. Estimate 95% intervals for paired improvements by resampling whole sessions within phones and phones across the cohort. Sparse coverage, unstable intervals or disagreement across phones leave the decision inconclusive.

Require at least 10% lower median absolute error than **both** baselines with no worse p95 against either, consistent gains across phones and separate approval before any behavior change.
