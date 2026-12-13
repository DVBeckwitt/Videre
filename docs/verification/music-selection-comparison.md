# Manual Music selection comparison

## Method

The offline fixture taps a Music search result while another song plays. Each
trial starts with an empty in-memory profile, a fresh service and a confirmed
advancing sample from the previous song. The test runs the application’s
selection, catalog requests, metadata parsing, candidate selection and decoder
handoff. The HTTP transport returns scripted JSON. The test audio platform
reports READY at position zero. Only a subsequent play command followed by a
positive position sample at nonzero gain counts as a start. The fixture also
answers Android’s independent native-playhead queries from its monotonic
simulated decoder clock. The test records the media source’s
fixture ID independently of the queue’s displayed ID.

Each run includes 20 trials for each of 12 scenarios, interleaved in the same
order. Six scenarios have an eligible playable source. Six should leave the
previous queue selection in place. A correct abstention counts toward expected
outcomes, but contributes no start or latency sample. Accuracy among starts
uses every source that advanced, including a source with the wrong credit.
An equally ranked second upload is correct in its scripted scenario because
both recordings have identical audio credits, version and duration, and the
first upload cannot open.

The monotonic timer starts immediately before the selection call. It ends at
the first simulated positive position sample from a newly selected source.
For the saved-backup case, the verified search on B finishes before timing and
request counting begin. A second timer reading captures when the selection
future finishes and the test reads the queue identity. The mock delays HTTP responses
and decoder opens by 5 ms each and advances the simulated playhead 10 ms after play. The service’s
injected retry wait resolves immediately. Catalog requests and decoder opens
are counted separately. Percentiles use the nearest-rank method, include the
first trial and exclude attempts without a correct start.

The two runs use Windows 11 build 26300, Flutter 3.35.3 (`a402d9a4`) and the
repository’s locked dependencies. Measured times include host scheduling.
The isolated snapshot matched all 1,033 compared application and vendored
Dart sources, localization inputs, dependency manifests and fixture files at
the start and end of the candidate run, with line endings normalized. After the run,
all 1,029 production source and manifest inputs in this comparison still
matched their recorded SHA-256 digests byte for byte. The
candidate production manifest had SHA-256
`66d4778d83ebd768affc70fb97bae2830b5ed971631277cc9481dd01c3dd7cf9`.
The release notes were then updated. The final packaging manifest had SHA-256
`9c7519cc50bfed226d2fcfb34bf02f74b85b86b0e6c277defe2af16059e767d0` and
matched all 1,029 tested production inputs.
Real network latency, audible mixer output, audio focus, background playback
and Back or remote input require separate Android checks.

## Reproduction

The offline validator runs one trial for each scenario. For the repeated
comparison, restore the repository-pinned dependencies and run the fixture
from the project root.

```powershell
.\submodules\flutter\bin\flutter.bat test --no-pub --reporter expanded --dart-define=MUSIC_SELECTION_REPEATS=20 test/music/music_selection_comparison_test.dart
```

To reproduce the baseline, use a separate source snapshot of
`a3bf41bf73c0fe8d783dd290625cd9e0c8e2d971` with the same fixture file. It
prints one `MUSIC_SELECTION_SAMPLE` JSON record per trial before asserting the
requested behavior. Five of the 12 scenarios fail in each baseline round.

## Results

The baseline and the integrated candidate each ran 240 manual selections on
December 13, 2026. All 240 candidate trials passed their assertions on source identity,
retained selection and request bounds.

| Measured outcome | Baseline | Candidate |
| --- | ---: | ---: |
| Correct source advanced / eligible selections | 40/120 | 120/120 |
| Correct source / all new sources that advanced | 40/60 | 120/120 |
| Previous selection kept / cases requiring abstention | 100/120 | 120/120 |
| Expected result across all scenarios | 140/240 | 240/240 |
| Catalog requests / all selections | 460/240 (1.92) | 420/240 (1.75) |
| Decoder opens / all selections | 80/240 (0.33) | 140/240 (0.58) |
| Correct first-progress latency, p50 / p95 | 37.1 / 45.1 ms | 34.7 / 68.1 ms |
| Same two successful scenarios, p50 / p95 | 37.1 / 45.1 ms | 33.7 / 39.6 ms |
| Selection completion on the same two scenarios, p50 / p95 | 27.7 / 33.9 ms | 192.8 / 206.5 ms |

With manual crossfade Off, the candidate started the selected source at audible
gain before updating the queue. The queue handoff waited for two independently
sampled native positions to advance. This accounts for the separation between
first-progress latency and selection completion on the two controls.

The four newly recovered scenarios change the latency distribution. The slowest
candidate case opened a second alternate after the first refused, taking
64.0/74.5 ms at p50/p95. Only the ordinary source and the single transient 503
have correct starts on both revisions. Host load and timer scheduling varied
between runs, so small differences on those controls are inconclusive.

Each row below contains 20 trials per revision. Request counts are per
selection and were constant across trials in each cell. A correct outcome
includes the six rows that should retain the previous selection.

| Scripted response or media condition | Correct baseline → candidate | Catalog requests baseline → candidate |
| --- | ---: | ---: |
| Ordinary same-instance source | 20 → 20 | 1 → 1 |
| Integer adaptive bitrate | 0 → 20 | 2 → 1 |
| Relative media URL with repeated query keys | 0 → 20 | 2 → 1 |
| Search verified original on B, configured A returns structured 410 | 0 → 20 | 2 → 2 |
| Structured 404, first alternate decoder refuses, second can play | 0 → 20 | 3 → 4 |
| Structured 404, first alternate details return 503 | 20 → 20 | 3 → 3 |
| Structured 404, candidate with conflicting distributor artist credit | 0 → 20 | 3 → 2 |
| Original details return 503 once, then succeed | 20 → 20 | 2 → 2 |
| Original details repeatedly return 503 | 20 → 20 | 2 → 2 |
| Original details return bare 404 | 20 → 20 | 1 → 1 |
| Original details return 403 | 20 → 20 | 1 → 1 |
| Original details return 429 with Retry-After | 20 → 20 | 1 → 1 |

In the verified-backup case, both versions made two catalog requests after the
tap. The baseline’s second request searched for a replacement on A. The
candidate requested the original recording on B. In the two-alternate case,
the candidate’s fourth catalog request fetched the second alternate’s details.
It used one search page across both decoder attempts.
