# Session log

Portable, curated summary of what was discussed and done. Newest first.
This is **not** a raw transcript: keep it short, factual and free of secrets or user data.

## 2026-11-21 — Portable AI handoff kit installed

- **Asked:** Make the repository easy to hand to another AI assistant with context about what
  was done.
- **Done:** Added the handoff protocol to `AGENTS.md`, created `CLAUDE.md`, `docs/HANDOFF.md`,
  `docs/SESSIONS.md`, `docs/DECISIONS.md`, `scripts/handoff.mjs` and the `docs/CONTEXT.md`
  ignore entry. Removed `AGENTS.md` from `.gitignore` so the instructions travel with the repo.
- **Decisions:** Curated session log instead of raw transcripts; context pack generated on demand.
- **Verified:** `node scripts/handoff.mjs check`. The build/test suite was not rerun in this session.
- **Next:** Fill in project-specific goals at the next working session.

## 2026-11-20 — Floating drawer and settings fixes

- **Done:** Draggable floating drawer with preserved position; reliable settings activation and
  resizing; floating-window audit tests; version 1.0.5.
- **Verified:** `swift test` and the E2E suite at that time.
- **Next:** Continue with whatever the next session records.
