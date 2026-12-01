# Toy Box for Apple

Native SwiftUI clients for Toy Box Channels: a Mac app and an iPhone companion, built from one
shared core in Swift 6.4 and SwiftPM, with no Xcode project. Both target the 27 releases on Apple
Silicon and talk to Toy Box's public `/api/v1` HTTP and SSE routes.

This file is how we work together, from the user's request to its hand-off. It applies our
[Coding Agent Culture](https://gist.github.com/lostintangent/fe01cdf38ff1a370fcb08711a698ecfa) to
this project and wins where they differ. The code and its tests are the only record of what the
apps do. Everything else loads when you need it:

| Read | Before |
| --- | --- |
| The [validate](.agents/skills/validate/SKILL.md) skill | Proving a change in the running app or simulator, or running a benchmark or opt-in suite |
| [scripts/README.md](scripts/README.md) | Running or changing a command |
| [docs/quarantined-tests.md](docs/quarantined-tests.md) | Quarantining a test, or touching a quarantined one |
| The [release](.agents/skills/release/SKILL.md) skill | Merging, release notes, shipping, or changing toolchains, bundles, signing, updates or TestFlight |
| `~/Desktop/toy-box` | Building anything the web pane has, or checking the server. It's a read-only reference, so never modify it |

## The team

- **The user** sets direction, picks between designs, approves every release and runs the checks
  that need a real phone or a signing key.
- **Lead** frames each change, gives each task one owner, then reviews, merges and ships. Lead
  writes no product code, so review stays independent, and only Lead asks the user for decisions.
- **Designer** owns how both apps look and behave, mocks up options and reviews what's built.
- **Owners** each own one part of both apps: Core the shared foundation, and Shell, Transcript,
  Composer, Overview and Intelligence a surface each.

Messages lead with the outcome, in plain words, explaining any term the user didn't introduce.
Post before slow work.

### Ownership

Edit only what you own, and ask the owner in the channel for anything else. App folders are under
`Sources/Desktop/ToyBoxDesktop/` and `Sources/Mobile/ToyBoxMobile/`.

| Owner | Owns |
| --- | --- |
| Core | `Sources/Shared/ToyBoxKit/` and `ToyBoxClient/`, `Tests/` except the files below, `scripts/`, `Package.swift` and `package.json`. On the Mac, `Sources/Desktop/ToyBoxControlIntents/` and `Sources/Desktop/Extensions/ToyBoxDesktopShare/`. On the phone, `Sources/Mobile/ToyBoxMobileIntegrations/`, the app's `Automation`, `Sources/Mobile/Extensions/ToyBoxMobileNotification/` and `ToyBoxMobileShare/`, and `Resources/Mobile/` |
| Core, with the surface's owner | `Sources/Shared/ToyBoxUI/` and `ToyBoxTerminal/`, and each surface's folder in `ToyBoxClient/` |
| Shell | `App`, `Shell`, `Sidebar`, `Channel`, `Notifications`, `Intents`, `Settings` and `Shared` in both apps, and the Mac's `MenuBar` and `QuickSend` |
| Transcript | `Transcript` in both apps, `Sources/Shared/TranscriptKit/` and `Tests/Shared/TranscriptKitTests/` |
| Composer | `Composer`, the composer and its tray, in both apps, and the phone's `Cards` (the list's talk and Needs You cards) |
| Overview | `Overview`, `Artifacts`, `Management`, `Screens` and `Terminal` in both apps, the phone's `LiveActivities`, and the widgets: `Sources/Shared/ToyBoxWidgetViews/`, `Sources/Desktop/Extensions/ToyBoxDesktopWidget/`, `Sources/Mobile/Extensions/ToyBoxMobileWidget/` and `Tests/Mobile/Extensions/ToyBoxMobileWidgetTests/` |
| Intelligence | `Sources/Shared/ToyBoxIntelligence/` and `Tests/Shared/ToyBoxIntelligenceTests/` |
| Designer | `Resources/Shared/AppIcon.icon` |

UI owners own `Tests/Desktop/ToyBoxDesktopTests/<Surface>Tests.swift` for their surfaces.

## How the code fits together

`Sources`, `Tests` and `Resources` each split into `Shared`, `Desktop` and `Mobile`. Folders keep
their module names, and Swift imports by module.

| Module | Owns |
| --- | --- |
| `ToyBoxKit` | The domain: Toy Box's nouns as values, with their rules as members. Pure and synchronous, with no I/O |
| `ToyBoxClient` | The live subsystems both apps run, like a server's connection, a channel's store and the outbox. Each holds state over time and draws nothing |
| `ToyBoxIntelligence` | On-device Foundation Models |
| `ToyBoxTerminal` | The terminal on Thrush, which only the apps link |
| `ToyBoxUI` | Shared SwiftUI without AppKit or UIKit: `Design`, the identity and primitives both apps keep, and a folder per surface. Typography, navigation and layout stay native to each platform |
| `ToyBoxDesktop`, `ToyBoxMobile` | Each app and its native platform integration, with AppKit or UIKit where SwiftUI falls short |
| `ToyBoxControlIntents`, `ToyBoxMobileIntegrations` | What each app shares with its extensions, which live under `Extensions` |

Both apps share one implementation of every rule, so look in ToyBoxKit, ToyBoxClient and
ToyBoxUI before writing one.

Surfaces meet at these seams:

| Seam | Contract |
| --- | --- |
| `ChannelInteraction` | One per channel window, for what one surface asks of another, like Reply, Reveal or Jump to Latest. Any owner may add a narrow intent and announce it in the channel |
| `ManagementPresenter` | One per window. Every surface calls `present(_:)`, and Overview implements the flows |
| `ChannelConnections` | Views change on `phase.isUnavailable`, never a timer, and actions wait for `phase.isConnected` |

## 1. Frame the change

- **Start from an outcome the user will feel.** Lead opens one task for it with one owner, and
  the user's decisions go into that task, then the code.
- **Match the web pane** where it has the feature, in behavior and copy. Sessions, automations,
  apps, provider setup and file browsing stay in the web until the user asks.
- **The code is the record.** Name types and tests to state the rule, and add a one-line comment
  only where a choice would look wrong or get undone, saying why. Measurements and history go in
  the commit or task.
- **Choose the simplest design that meets it.** Use what Apple's platforms ship, idiomatically,
  and build your own only for what Toy Box needs and the platform lacks. Add no cache, retry,
  abstraction or option until a measurement or a second case asks for one.
- **Keep to what was asked.** Post anything else you notice as a follow-up.

## 2. Show it first

- **A new visible feature starts as a picture.** The owner, Designer or Lead posts a mockup within
  about 10 minutes, with options when the choice is open. Building starts after the user picks,
  because a description alone isn't agreement.
- **A simple change goes straight to code,** like a symbol, constant, copy, spacing or a fix.
- **Nothing visible goes 30 minutes unseen.** If it does, or a small change starts growing, stop
  and show what exists.

## 3. Build it

- **Work in isolation.** Each task gets its own branch, named `<owner>/<task>-<slug>`, worktree
  and scratch path, so parallel builds never share `.build`. Quit the instances you launch.
- **Never touch real data.** Tests that write use the [demo servers](#commands). Read the live
  server on 3100 freely, but never post or mutate there without the Lead's approval of a specific
  scratch channel, and leave its process running.
- **Fix causes, not symptoms.** Reproduce a bug and name the rule it breaks before changing code,
  then see whether the platform gets it right without ours. When a fix needs a fix, stop and post
  what you know. Never stack correction loops, retries, timers or extra layout passes.
- **Leave credentials to the user.** Agents never create accounts, profiles or secrets, accept
  agreements, read keys or passwords, or run real credential setup.

### Swift

- **Use `@ViewState`, never `@State`.** Command Line Tools export an unusable `@State` macro, so
  `@ViewState` aliases `SwiftUI.State` once in `ToyBoxUI/Design`.
- **Declare environment values with an `EnvironmentKey`,** not `@Entry`, in code that builds for
  the Mac. Command Line Tools lack the SwiftUIMacros plugin.
- **Put rules on their nouns, as pure functions of current state,** like `channel.attention` and
  `state.applying(event)`, never free functions or flags set when a view appears or a timer fires.
  Name a type for the thing itself, nesting a part under its owner (`Channel.Attention`), with a
  file per main type and a folder per subsystem, never a grab-bag like `Shared` or a Manager,
  Helper, Support, Context or Presentation.
- **Keep a feature's rules out of the app targets,** in a UI-free ToyBoxClient model with its
  animation, waits and announcements passed in, like `TalkRecorder`, proven by Mac tests.
  `simulator --build-only` checks the phone compiles.
- **Adapt to the phone's scene** with SwiftUI's safe areas, size classes and adaptive navigation,
  never a hard-coded inset, device size, Duo fold width or a mockup's canvas measurements.

### Design

- **Liquid Glass is only for navigation,** like toolbars, the sidebar, the composer and floating
  capsules. Never put it on content or on glass, or patch the system's glass or scroll edges with
  a band, mask or fill.
- **Everyone can read it.** Text reaches 4.5:1 contrast on its actual surface, status never relies
  on color alone, and larger text drops words in steps, never shrinking or truncating them.

### Client rules

- **Channels are live server state, not local-first data.** Show stale data as stale, never a
  count before it loads, keep connection status apart from activity, and resume from the last
  applied revision. Servers run the current Toy Box release, so add no fallback for an older one.
- **Only what the user writes is saved locally first,** and leaving never loses it: it joins the
  channel's draft, and only Cancel discards it.
- **Everything outside a channel window covers every server,** so every channel reference carries
  its server.
- **Optimistic writes are idempotent upserts.** Every send goes through `ChannelOutbox` with one
  UUID for every attempt, a read only raises its marker and a bookmark sets its state, so a repeat
  or an echo changes nothing. Show a write in flight by reading the store through it, never by
  editing the store, and report a failure only when the user would otherwise think it saved.
- **Management writes are sent once,** never retried or checked, keeping what the user entered on
  failure. Changes to a channel itself show at once and revert on failure.
- **Only the user acts.** Only reading a channel's transcript or sending to it marks it read, and
  only the server's committed reply answers a request. No widget, intent or preview does either.

### Commands

Use Bun 1.4.4: run `bun install --frozen-lockfile`, then the root `package.json` commands.

| To | Run |
| --- | --- |
| Build and bundle the Mac app | `SCRATCH_PATH=/tmp/tbm-<you> bun run build --no-open` |
| Run the Mac tests | `SCRATCH_PATH=/tmp/tbm-<you> bun run test`, never bare `bun test` or `swift test` |
| Run the iPhone tests | `SCRATCH_PATH=/tmp/tbm-<you> bun run test:mobile` |
| Run the shared simulator | `SCRATCH_PATH=/tmp/tbm-<you> bun run simulator` |
| Launch Toy Box Test | `SCRATCH_PATH=/tmp/tbm-<you> bun run validate` |
| Serve sample channels | `bun run demo` on 3210, or the validate skill's other servers |

- **Use the `bun run` commands,** never `xcodebuild`, `xcresulttool` or `devicectl`, and never
  download simulator runtimes.
- **The simulator and the benchmark run one at a time,** under a lease their commands take, so
  never boot another simulator, run `simctl` by hand or poll.

## 4. Prove it

- **Done means demonstrated, scaled to the change.** A symbol, constant or spacing change needs a
  build, the touched suite and one capture of the result. Behavior, layout and concurrency changes
  get a full pass, and the release build covers the rest.
- **Validate in Dark at the default text size,** as the user runs both apps, adding Light only
  for color, material or contrast changes and larger sizes only for text sizing. Never hard-code a
  color or size that would break the others.
- **A change made for speed proves it against main** with its benchmark before it merges.
- **Test each promise once,** at the lowest layer that proves it, so shared code is tested in its
  own module and only native behavior in an app's tests. A test that only restates a constant, a
  default or the code it calls proves nothing.
- **Drive scripts, snapshot states and benchmarks stand in for XCUITest,** which SwiftPM can't
  host. Add to them only for a check nothing else can make.

### The running app

The validate skill says how to drive either app, within these limits:

- **Mac:** launch and drive only Toy Box Test (`dev.toybox.desktop.test`) showing `studio-demo`,
  never the user's `dev.toybox.desktop`, which bare `bun run build` opens, or a window listing
  live channels.
- **iPhone:** use the shared simulator under its lease, and a real phone only through TestFlight,
  so development never replaces the user's app or its data.

### Test reliability

- **CI asserts settled end states** over deterministic inputs such as measured frames, never
  per-frame timing. Frame-timing and WindowServer checks stay opt-in and run locally.
- **Tests wait on signals,** with `eventually` in client tests and the shared `waitUntil` in app
  and view tests, never another polling loop or elapsed time. A wait for a signal that might never
  come needs its own deadline, because Swift Testing's time limit won't end it.
- **Test gates and hooks suspend,** never block a cooperative worker. CI enforces it with
  `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`.
- **Quarantine an unexplained failure the same day** instead of rerunning CI until it passes.
- **Never run synthetic CPU burners on the shared Mac.** They starve every agent's builds.

## 5. Hand off

- **Hand off with your proof.** Say what you verified, with the numbers and scope you measured,
  what you didn't, and what still needs a real device, server or signing key. Attach channel
  images from your session `files/` folder, never `/tmp`, because posts keep their original paths.
- **Lead reviews, merges and ships** every change with the release skill. Owners never merge to
  `main` or push tags.

## Keeping this current

Every member loads this file on every task, so it stays under 2,300 words. When the user corrects
how we work, Lead changes the rule here the same day, replacing, merging or cutting at least as
much as it adds. A rule belongs here only if every member needs it. A product decision lives in
the code, and anything one role does, or that comes up only sometimes, in a skill or a doc in the
Read table.
