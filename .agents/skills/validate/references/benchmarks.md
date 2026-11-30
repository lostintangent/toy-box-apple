# Benchmarks

`SCRATCH_PATH=/tmp/tbm-<you> bun run benchmark [--summaries] [switch|messages|paging|scroll|place|resize|key|history ...]`
builds the release `dev.toybox.desktop.benchmark` app, runs each scenario on a fresh
`bun run demo:perf`, prints each result against its budget and exits 1 if any is over. The spec's
Performance budgets define busy time, saturated spans and frame gaps.

The benchmark compiles under `TOY_BOX_BENCHMARK`, which debug builds define and the benchmark's
release build adds, so CI keeps building and testing it. The shipped release build leaves it out,
so any reference to it goes inside `#if TOY_BOX_BENCHMARK`. Prove a change that touches it with
`swift build -c release` too.

- Leave the window uncovered, and leave the pointer still, away from the edges of its screen. The
  window opens away from the pointer, and `messages` and `scroll` also measure with the transcript
  moved under it, where a person reading or scrolling rests it. Their results say which case each
  line is.
- `key` runs only when named. It takes focus for about 45 seconds and measures key-window CPU with
  4, then 20, working agents to expose continuous animation. Warn the user first.
- `place` runs only when named. With `messages`, `paging` and `scroll`, it checks that the reader's place
  holds, against the spec's place budgets in points: arrivals, page inserts, a resize while following and
  a reveal two pages back. A resize mid-read is an information line without a budget.
- `resize` runs only when named. It loads all of `scroll-demo`'s history and drags the window's right
  edge in and out through AppKit's live resize, one step a frame, once following and once mid-read. It
  reports dropped frames, busy time a drag step and where the rows ended, without budgets. The window
  sits where the dragged edge stays clear of the screen's edges and middle, where macOS tiling snaps it.
- `history` runs only when named. It opens `history-demo` at its latest page and wheels up through
  every older page to the top, then back down. Each way it reports dropped frames, frames over 50 ms,
  the longest frame and each frame over 34 ms, and on the way up when each page loaded, without
  budgets. It's the bar for the Mac's first scroll back, so compare it against main.
- Catch-up summaries stay off unless you pass `--summaries`.
- Only one benchmark runs at a time on this Mac. Others wait for it, so never poll for one yourself.
- Under load, compare main-thread CPU. Scroll's CPU ms per 1,000 native points and paging's CPU ms
  per older page are informational. Judge wall-clock hitches only on a quiet machine, since busy
  time includes scheduling delays.

