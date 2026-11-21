# Debugging playbook

Hard-won lessons. Read before debugging UI/event bugs. Linked from `AGENTS.md`.

## Case study: the "dead buttons" loop (2026-11-21)

**Symptom:** Export/Backup/Restore buttons did nothing in the settings window; the
same actions from the menu bar worked.

**Root cause (found only after instrumenting the live app):**
`SettingsWindow.startsBackgroundDrag` converted `event.locationInWindow` into the
content view's own (flipped) coordinate space and then passed that point to
`hitTest`, which expects the *superview* space. Every point shifted by the content
height, so clicks in the lower half of the window hit the stack background and were
swallowed as window drags. Buttons in the upper half worked — which is why the bug
looked random.

**Why it took so many iterations (the loop):**

1. **Verified with an instrument that bypassed the failing layer.** The first E2E
   probe used `NSButton.performClick`, which calls the action directly and never
   exercises `sendEvent`/hit-testing. It reported "works", so a wrong hypothesis
   (panels behind other windows) was shipped as 1.3.1.
2. **Guessed instead of measuring.** Two plausible causes (z-order, Spaces) led to
   full rebuild/package/install cycles each, without any evidence about the actual
   event path.
3. **Ignored a decisive clue.** "Menu works, settings buttons don't" already
   localizes the fault to the settings window's event handling — the first test
   should have been a real mouse click on those buttons.
4. **Trusted in-process event simulation.** Synthetic `NSEvent`s posted in a test
   process (non-key window, no window-server tracking session) do not drive
   `NSButton` tracking; their results were misleading in both directions.
5. **No stop rule.** Hypotheses were alternated without a budget. One instrumented
   run (log `sendEvent` → hit result → action entry) resolved it immediately once
   it was finally done.

## Rules

- **R1 Reproduce the user's exact interaction first**, before changing code. Use a
  real mouse click (see below), not `performClick`, when the report is about clicks.
- **R2 Verify at the failing layer.** A test double that skips the suspected layer
  proves nothing about it. Choose the instrument accordingly.
- **R3 One instrumented run beats N hypothesis cycles.** When two causes are
  plausible, add temporary boundary logging (event received? hit result? action
  invoked?) and run once. Remove the instrumentation before committing.
- **R4 Stop rule:** after two failed hypotheses for the same symptom, stop guessing
  and instrument. Never ship a fix whose failure you could not reproduce.
- **R5 In-process UI event simulation is unreliable** (non-key windows, tracking
  loops, posted events). For click paths, use real `CGEvent` clicks in the running
  app. Keep CI checks at deterministic layers (pure decision functions, actions).
- **R6 Record the root cause and the verification command** in `docs/SESSIONS.md`
  and the requirement entry in `docs/REQUIREMENTS.md`.
- **R7 Clean up modal state around automated click tests.** A leftover sheet from a
  previous run covers the window and makes later clicks look dead. Dismiss sheets
  before and after each run, and detect them via the topmost element at the click
  point (`AXUIElementCopyElementAtPosition` → walk up to `AXSheet`), not via the
  window's `children` (sheets are not always listed there).

## Procedure for settings/drawer click bugs

1. Reproduce with a real click: activate the app, open the window via the drawer
   (`⌘⇧V` → "More" → "Settings…"), then post `CGEvent` mouse down/up at the button's
   `AXPosition + AXSize/2` (Accessibility API; requires Accessibility trust for the
   driving process). Check for the expected sheet/window afterwards.
2. If the click is swallowed, instrument `SettingsWindow.sendEvent` /
   `startsBackgroundDrag` and the action entry with temporary file logging, rebuild,
   click once, read the log.
3. Fix, then verify again with the same real click **and** the deterministic tests:
   - `SettingsWindowClickTests` asserts `SettingsWindow.shouldStartBackgroundDrag`
     is false for every visible control (the exact coordinate rule).
   - E2E `extended.data.button-flow` clicks the buttons via `performClick` and
     asserts the sheets open (action + presentation layer).
4. Remove instrumentation, run `swift test` and `./scripts/package-dmg.sh`, install,
   commit, push, tag, refresh the release (`AGENTS.md` handoff protocol).

## Notes

- `NSView.hitTest(_:)` takes a point in the receiver's **superview** coordinate
  space. For a window's content view that is the window base space — the same space
  as `NSEvent.locationInWindow`. Do not convert into the view's own space first.
- `performClick` bypasses `sendEvent`; it cannot catch event-routing bugs.
- Multiple displays: the settings window can sit on a secondary display with
  negative global Y; AX positions and `CGEvent` coordinates share the top-left
  global origin, so they can be used together directly.