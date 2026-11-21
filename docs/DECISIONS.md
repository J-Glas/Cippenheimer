# Decisions

Short architecture decision records (ADRs). Newest first.

## 2026-11-21 — Adopt the portable AI handoff kit

- **Context:** Another AI assistant must continue work without the previous chat.
- **Decision:** Keep `AGENTS.md`, `CLAUDE.md`, `docs/HANDOFF.md`, `docs/SESSIONS.md` and
  `docs/DECISIONS.md` in the repository; generate `docs/CONTEXT.md` on demand and keep it
  untracked.
- **Consequences:** The repo carries its own context. Session summaries are curated and
  portable; raw transcripts are not committed. `AGENTS.md` is now tracked.
- **Alternatives:** Rely on chat history (not portable), commit raw transcripts (noisy,
  privacy risk).

## 2026-11-19 — Apple frameworks only, no permission prompts

- **Context:** The app must be privacy-focused and avoid Input Monitoring/Accessibility prompts.
- **Decision:** Use Carbon `RegisterEventHotKey` and `NSPasteboard` polling; never request
  Accessibility. Auto-paste is best-effort only when access is already granted.
- **Consequences:** No system permission dialogs; auto-paste falls back to copy-only.
- **Alternatives:** `CGEventTap`/global event monitors (rejected: requires permissions).
