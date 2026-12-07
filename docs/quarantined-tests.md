# Quarantined tests

A test that fails on main without an identified code cause moves behind an explicit opt-in the
same day, rather than staying in the merge gate while CI reruns or timing races get patched in
place. Its entry here names the opt-in and an owner, and records the failed run, the diagnosis so
far and a follow-up task. Quarantine changes gating, not responsibility for the failure.

A test returns to the gate only with its cause found and deterministic coverage, never by loosening
assertions or adding retries, and a passing rerun doesn't restore one. Delete its entry then, since
git history keeps closed incidents.

## Image-strip wheel input

- Composer's t412 image-strip failure was synthetic wheel input during display sleep.
  Core's 2026-10-26 foundation Mac gate, based on `9bada33`
  with no Mac/view changes, failed at `ComposerTests.swift:1468` after 31.199 seconds:
  "Timed out waiting until the overflowing strip scrolls sideways" (373 desktop tests, one issue).
  The failed run is `r2-foundation-mac-gate.log` in Core's session files, preserved in Composer's
  session as `image-strip-scroll-readiness-failed-9bada33.log`. The original log's birth and
  modification times bound the run to 23:32:36-23:36:11 PDT. System power logs record the display
  off from 22:37:54 until 23:43:59, covering the whole run. Transcript already guards against
  this AppKit limitation. `t412-incident-display-timing.log` in Composer's session preserves
  those timestamps. `imageStripKeepsOneHeightWhenItsImagesOverflowAndStillScrolls` now covers
  both scroller styles, equal height, real overflow, constrained native clip scrolling to the
  trailing edge and back, and trailing-edge visibility synchronously in CI. The unchanged
  wheel-input assertions and 30-second deadline remain in `imageStripOverflowRespondsToWheelInput`,
  behind `TOY_BOX_TEST_IMAGE_STRIP_SCROLLING=1`. Failure diagnostics include geometry, window
  visibility, display sleep and session lock state. Composer owns both cases. The wheel-input case
  stays opt-in, because native wheel animation needs an awake, unlocked Mac.

## Paging after a window drag

- `TranscriptTests.pagingDownAfterADragHandsThePlaceBackToTheHold` is quarantined in t1259, behind
  `TOY_BOX_TEST_TRANSCRIPT_DRAG_PAGING=1`. Owner: Transcript. Its assertions are unchanged, and the
  default run skips it with its reason.
- First seen in CI on #152's Mac `test` job,
  [run 44408393445](https://github.com/lostintangent/toy-box-apple/actions/runs/44408393445), on
  `aa08fc950`, which touches only the artifact viewer. Page Down moved, then Page Up didn't:
  "Paging up went from 2306.0 back to 2306.0" (`TranscriptTests.swift:708`), after 15.9 seconds.
- The cause is not established, and it never reproduced locally, alone or in the full suite. The
  candidate is that CI's Page Down reached the end, and SwiftUI then reported Page Up together with
  a row measuring taller, which followed the latest message back to the end. t1259 fixed that rule,
  with `TranscriptScrollTests.aReaderWhoMovesUpStopsFollowingEvenWhenRowsResizeInTheSameUpdate`.
  Restoration needs CI to show this was the cause, or the cause found, with deterministic coverage.

## Width drag while reading

- `TranscriptTests.draggingTheWidthWhileReadingKeepsTheReadersRow` is quarantined in t1371, behind
  `TOY_BOX_TEST_TRANSCRIPT_WIDTH_DRAG=1`. Owner: Transcript, with t1373 as the follow-up. Its
  assertions are unchanged, and the default run skips it with its reason.
- First seen on main's Mac `test` job at the #200 merge,
  [run 44977328314](https://github.com/lostintangent/toy-box-apple/actions/runs/44977328314), on
  `f2972ce6f`, whose only source change is the phone's `TranscriptScroll`, which the Mac doesn't
  use. The drag through 480, 440 and 400 held m28 within 1 pt, then widening to 520 left it unbuilt:
  "m28 moved from (68.0, 7.0, 366.0, 57.0) to (inf, inf, 0.0, 0.0)" (`TranscriptTests.swift:764`),
  after 15.5 seconds.
- The cause is not established, and it never reproduced locally: alone, in 48 concurrent rounds, in
  the full suite, by wheel and by scroller, widening before the drag's rebuild lands, or with single
  width changes from 360 to 900. Locally every round rebuilds m28 after the drag, hands off, then
  places it natively at 520, with the bottom gap near 800.
- The first candidate is a non-live width pass whose estimates bring the bottom within 48 pt. That
  sets `isAtBottom`, because the guard in `ConversationTranscript` covers only a building rebuild
  and live resize, so the hold stands down and follows the latest. The second is
  `holdReadingPlace` replacing the anchor when the new frames lack it. Restoration needs the cause
  found, with deterministic coverage.

## Load Older failure row

- `TranscriptTests.theLoadOlderRowGrowsForAFailureRetriesAtTheTopAndLeavesNothingAtTheBeginning` is
  quarantined from t1292, behind `TOY_BOX_TEST_TRANSCRIPT_LOAD_OLDER_FAILURE=1`. Owner: Transcript. Its
  assertions are unchanged, and the default run skips it with its reason.
- First seen in CI on #186's Mac `test` job,
  [run 44954848528](https://github.com/lostintangent/toy-box-apple/actions/runs/44954848528), which
  changes only the intelligence stub. `harness.capture.frames["m31"]` was nil at
  `TranscriptTests.swift:390` after 38.4 seconds. It passes locally in 3 to 8 seconds, on main and on
  #186's branch, and it's the test's first failure in the last 15 failed runs. It opens with nothing
  unread, so it never asks the intelligence stub #186 changes.
- The cause is not established. The log doesn't say which of the test's two reads of m31 failed. It
  failed 0.13 seconds after `HTMLUnderlapsTheBarsAndRestoresItsReadingPosition` opened its third
  window, so the candidate is that another test's window took the transcript's window off screen while
  its rows were built. Restoration needs the cause found, with deterministic coverage.

## Older Find reveal

- `TranscriptTests.findingOlderMessagesDoesNotPageTheTranscriptUntilNavigation` is quarantined in
  `9fc0af6fa`, behind `TOY_BOX_TEST_OLDER_FIND_REVEAL=1`. Owner: Transcript, with t255 as the
  follow-up. Its assertions are unchanged.
- First seen on main's Mac `test` job,
  [run 40148398608](https://github.com/lostintangent/toy-box-apple/actions/runs/40148398608), on
  `43d015a`, which touches only the README. History reached sequence 1, but m2 stayed offscreen:
  landed true, gap 2914, clip (0, 1890, 503, 480), document (0, 0, 503, 5148).
- The cause is not established. The gate now covers unmeasured, stale and shifting reveal layouts
  with deterministic inputs. Restoration needs the older-match reveal diagnosed, with deterministic
  coverage.

## Live Text after paging back

- `ImageViewerLiveTextTests.onlyTheSettledCurrentImageIsAnalyzed` is quarantined in t1429, behind
  `TOY_BOX_TEST_LIVE_TEXT_PAGING=1`. Owner: Transcript. Its assertions are unchanged, and the
  default run skips it with its reason. CI already skipped it, because its runners' VisionKit reads
  no text.
- First seen by Overview on 2026-11-26 in local full Mac runs on the shared Mac while the screen was
  locked. It failed on main before #222 merged in one of two runs, and on #222's branch, a package
  bump, in three of three. Each run took 53 to 85 seconds. After the viewer paged to the roadmap
  image, past it before it settled, and back to it, VisionKit returned an analysis with no text, so
  `liveText` was nil (`TranscriptTests.swift:1960`). The first image read "Release" every time.
- Transcript's six local runs the same day, three alone and three full, with the screen locked and
  load averages of about 90 to 160, all passed in 1 to 33 seconds.
- The cause is not established. The candidate is VisionKit's out-of-process analysis returning an
  empty result under heavier load rather than an error, since the viewer analyzes the same decoded
  bitmap each time and the cancelled visit never reaches VisionKit. A miss now reports what VisionKit
  read and what a fresh analysis of the same bitmap reads, which separates VisionKit from the bitmap.
  Restoration needs that miss explained, with deterministic coverage.

## Artifact sandbox response probe

- `ArtifactViewerTests.topLevelSandboxResponseProbe(policy:)`, in all three of its cases, is
  quarantined in `c2ca2adae`, behind `TOY_BOX_TEST_ARTIFACT_SANDBOX_PROBE=1`, with
  [#2](https://github.com/lostintangent/toy-box-apple/issues/2) as the follow-up. Owner: Overview.
  Its assertions are unchanged, and the default run skips it with its reason. The production
  renderer's isolation, network, anchor and replacement-navigation tests stay in the gate.
- First seen in CI on 2026-10-25, on a Transcript branch's Mac `test` job,
  [run 40177486556](https://github.com/lostintangent/toy-box-apple/actions/runs/40177486556), on
  `62ce23239`, whose artifact tests were unchanged from main's `f1c1ef7`. In the `control` case,
  once the page had its URL and stopped loading, `web.title` was empty instead of "Scripts ran",
  yet `window.sandboxProbe` then returned the expected control data, so the page's script had run.
- The cause is not established. The candidate is WebKit publishing the script's title after
  `isLoading` turned false. Restoration needs the cause found, with deterministic coverage, never a
  longer wait or a retry.

## Artifact HTML origin probe

- `ArtifactViewerTests.HTMLKeepsAnOpaqueOriginAndCanLoadOnlyTheServersFileResources` is quarantined
  behind `TOY_BOX_TEST_ARTIFACT_HTML_ORIGIN_PROBE=1` in t605. Owner: Overview. Its assertions are
  unchanged. Its 15-second `wait(until:)` became the shared `waitUntil` in t1131, which has a
  60-second deadline. Unquarantined, it passed in 0.449 seconds, and the default run skips it with its
  reason.
- First seen by Shell in a local full Mac run for t598 on the shared Mac, under ordinary multi-agent
  load, failing at the same `#require` (`ArtifactViewerTests.swift:705`). It has not failed in CI, so
  no CI run is cited.
- Under ten CPU-burner loops on the shared Mac, load about 630 to 770, two of three full Mac runs on
  `ab4af66` failed at the test's `wait(until:)` `#require` (`ArtifactViewerTests.swift:705`). The
  probe message never arrived, and `web.error` was nil. In the first of those runs, three other
  Artifact viewer tests also failed at that helper, and many unrelated suites hit the 60-second time
  limit. An unstressed full run passed in 4.1 seconds.
- A replacement that waited for the probe with no clock hung the whole suite. Under the same load,
  the 12-minute watchdog in `scripts/desktop/test.ts` fired while the test was still waiting, and its
  sample showed the wait parked after 12 minutes. The replacement was reverted. The Swift Testing time
  limit did not bound that wait, so a wait needs its own deadline.
- The cause is not established. Unmeasured candidates include WebKit delaying the `postMessage`
  probe, the content process launch, and the `fetch` of `/api/v1/channels` or the `pixel.svg` image
  load never settling.
- t607 instruments the probe without changing its assertions or waits. A pass-through navigation
  delegate records each callback WebKit reached: start, commit, finish, fail, failed provisional
  navigation and content process termination. The page posts progress marks after its API fetch,
  alias fetch and image load, and those marks go to a separate array, so the probe's result is
  unchanged. On a miss the test prints the trace, the marks, the renderer and web view state, and the
  fixture's requests before it rethrows. One instrumented run finished in 0.58 seconds. Three full Mac
  runs with the opt-in passed at load of about 330 to 390, and the probe finished in 0.8 to 1.5
  seconds. No miss occurred, so the test stays quarantined and the cause is still not established.
- Restoration needs the stalled step identified, with deterministic regression coverage. Restore it
  without loosening the assertions or adding retries. `arrivalsKeepTheSelectedIdentityAndRemovalDoesNotSubstituteANeighbor`
  and `HTMLUnderlapsTheBarsAndRestoresItsReadingPosition` used the same 15-second wait, now the shared
  `waitUntil`, and stay in the default gate. They failed only under the artificial burner load, alongside unrelated suites, which
  isn't evidence of a defect. Quarantine one only if it fails in CI or a full run without artificial
  load.

## Artifact same-document navigation

- All three cases of `ArtifactViewerTests.sameDocumentNavigationStaysInsideTheSandbox`, `"hash"`,
  `"toc"` and `"resource"`, are quarantined behind `TOY_BOX_TEST_ARTIFACT_LINK_NAVIGATION=1`.
  Owner: Overview. Their assertions are unchanged, and the default run skips them with their reason.
- First seen by Composer on 2026-11-14 in a local full Mac run for t1130 on the shared Mac, under
  ordinary multi-agent load with no burner. The `"toc"` case failed at the helper's `#require`
  (`ArtifactViewerTests.swift:724` on `ef5a561`): "The artifact did not reach its expected settled
  state." It has not failed in CI, so no CI run is cited.
- That helper took no source location, so the miss doesn't say whether the page never finished
  loading or its scroll message never arrived. Since t1131 the test waits with the shared
  `waitUntil` and its 60-second deadline, in two named steps, "the page finished loading" and "the
  scroll message arrived", so the next miss names its step. Like the origin probe, the test loads an HTML artifact
  from the fixture server and waits for a `postMessage`, so t607 follows both. Restoration needs the
  stalled step identified, with deterministic coverage, never a longer deadline or a retry.
- The `"resource"` case missed on 2026-11-30 in Overview's local full Mac run for t1548 at
  `c79824fca`, which changes no artifact code, under ordinary multi-agent load with no burner. The page
  finished loading, and then it failed at `ArtifactViewerTests.swift:250` after 65 seconds: "Timed
  out waiting until the scroll message arrived". So the link's click ran, but in 60 seconds no
  scroll message reached the probe, no navigation error was reported and nothing opened outside.
  The run 25 minutes earlier on the same Mac passed it. It has not failed in CI.
- The `"hash"` case, until then in the gate as `sameDocumentHashChangesStayInsideTheSandbox`, missed
  the same way on 2026-12-02 in Overview's local full Mac run for t1606 at `bdb03d7f7`, which changes
  no artifact code, at a load average near 700, mostly from Microsoft Defender, with no burner. The page
  finished loading, and after 67 seconds it failed at `ArtifactViewerTests.swift:250`: "Timed out
  waiting until the scroll message arrived". So `location.hash` was set, but no scroll message, error
  or outside open followed. Run alone on the same commit, it passed in 1.2 seconds. It has not failed
  in CI.

## Artifact external links on the phone

- `ArtifactWebRendererTests.externalLinksOpenTheBrowserInsteadOfReplacingTheEmbeddedDocument` is
  quarantined on the iPhone simulator in t1131, behind `TOY_BOX_TEST_ARTIFACT_PHONE_EXTERNAL_LINK=1`.
  Owner: Overview. Its assertions are unchanged, and the phone run skips it with its reason. Both misses were on the simulator, so the Mac runs the same shared test
  in the gate, and an external link opening the browser stays covered there.
- On 2026-11-10, under load averages of 59 to 170, the simulator's WebKit took 5.9 seconds to ask
  for the root document's policy and 8.7 seconds to start it, so the link opened after the
  then 15-second deadline. The deadline became 60 seconds in `1ce24856`.
- On 2026-11-14, CI's iOS foundation job in
  [run 43632443145](https://github.com/lostintangent/toy-box-apple/actions/runs/43632443145) stopped
  while this test was running, but the test didn't cause it. The CI simulator went down under the
  suite, one of six such losses since 11-10, which `test:mobile` now reports as a simulator loss, so that run doesn't count against it.
- The same day it missed the 60-second deadline in Overview's local full phone run for t1131, on the
  shared Mac at load averages of about 390 to 455 from ordinary agent builds and a freshly booted
  simulator, with no burner. It failed at the helper's `#require` (`ArtifactWebRendererTests.swift:40`,
  unchanged since `d53a8d9`): "The artifact did not reach its expected settled state."
- In the local 11-14 miss, the load returned, but the helper doesn't say whether the page never finished
  loading or the link never reached the navigation policy. Neither is measured. Since t1131 the test runs `load` in its own task and waits with the
  shared `waitUntil` in two named steps, each with a 60-second deadline. "The content rules compiled
  and the page started loading" covers the compile, and "the link opened the browser" reports
  whether the page was still loading. t607 follows it with the other WebKit settle misses. Restoration needs
  the stalled step identified, with deterministic coverage, never a longer deadline or a retry.

## A changed row redrawing in its cell on the phone

- `TranscriptTests.aRowWhoseValueChangesRedrawsInItsCell` in the phone suite is quarantined in t1560,
  behind `TOY_BOX_TEST_PHONE_ROW_REDRAW=1`, which `bun run test:mobile` passes to the simulator as
  `SIMCTL_CHILD_TOY_BOX_TEST_PHONE_ROW_REDRAW=1`. Owner: Transcript. Its assertions are unchanged,
  and the phone run skips it with its reason.
- First seen on main's iOS foundation job,
  [run 46538033626](https://github.com/lostintangent/toy-box-apple/actions/runs/46538033626), on
  `610476976`, which touches no transcript code. It passed on `bc43fd09e`. Marking row 28 redrew
  all 30 rows once each, in the order 10 to 20, then 0, 21, 1, 22 and so on to 9
  (`TranscriptTests.swift:829`), after 0.125 seconds.
- The cause is not established. Neither first candidate explains it. A forced environment change
  at the moment row 28 changed reconfigured all 30 rows locally, yet only row 28 drew, because a
  hosted row with an unchanged value keeps its body. Late first draws don't fit either, since row
  29 had already drawn before the reset and drew again. Every row's content was built fresh, so
  the cells or the list itself were rebuilt after the first wait. Three local runs drew only row 28.
  Restoration needs that rebuild explained, with deterministic coverage.

## Handoff joining a catalog request in flight

- `ChannelHandoffNavigationTests.resolvingShowsProgressAndJoinsTheExistingCatalogRequest` is
  quarantined in t1618, behind `TOY_BOX_TEST_HANDOFF_JOIN=1`, which the phone suite takes as
  `SIMCTL_CHILD_TOY_BOX_TEST_HANDOFF_JOIN=1`. Owner: Core, with t1618 as the follow-up. Its
  assertions are unchanged, and the default run skips it with its reason.
- First seen on main's iOS foundation job,
  [run 47849249364](https://github.com/lostintangent/toy-box-apple/actions/runs/47849249364), on
  `06482a55b`, which changes only the Thrush pin. It passed on `21d15aad3` an hour earlier. It hit
  its 60-second limit, then found `opened` nil, `phase` `.missing` and two catalog requests
  (`ChannelHandoffNavigationTests.swift:68-70`). The other 312 client tests passed.
- The handoff didn't join the test's request. It sent a second one, which the mock held open until
  URLSession's 60-second idle timeout failed it, so the catalog failed and the channel was missing.
  The candidate is that `first(listing:)` refreshes in a task group child, which hadn't started when
  the test saw `.opening` and answered the first request. Restoration needs that order shown, with
  a join the test can rely on.
