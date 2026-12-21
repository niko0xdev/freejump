# Shared Memory & Privacy

FreeJump keeps a single local SQLite memory store so every agent backend (Fast GUI, Claude Code, Codex, OpenCode, and Pi) shares the same concise tips, shortcuts, and user-stated facts.

## What memory stores, and what it never stores

- **Stored:** short reusable UI tips (capped at 140 characters), safe keyboard shortcuts (`cmd+...`), and short user-stated global facts.
- **Never stored:** chat transcripts, email or message bodies, document text, passwords, API keys, tokens, emails, phone numbers, card numbers, or content from password managers (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`) and secure text fields (`AXSecureTextField`).
- **Transcripts remain in memory only:** conversation history is never written to disk and clears on **New chat** or quit.

## Storage location and encryption at rest

- **Path:** `~/Library/Application Support/FreeJump/memory.sqlite` (alongside SQLite `-wal` and `-shm` sidecar files).
- **Permissions:** directory `0700`; database, `-wal`, and `-shm` files `0600`.
- **Encryption at rest:** the database is **not** separately encrypted by FreeJump beyond macOS FileVault and POSIX file permissions (`0600`).
- **Legacy migration:** on first launch after upgrading from `v0.7.2` or `v0.7.3`, any existing `app-memory.json` is imported once inside a single SQLite transaction and renamed to `app-memory.json.migrated`.
- **Corruption handling:** if `PRAGMA quick_check` fails on open, the corrupt file is moved to `memory.sqlite.corrupt-<timestamp>`, a fresh database is created, and a warning appears in **Settings › Memory**. Data is never silently deleted.

## First-run notice and defaults

- Memory is **on by default** after a one-time first-run notice explains what is stored, where it lives, and how to turn it off. The notice appears once per install and is not shown again after dismissal.
- **Settings › Memory** provides:
  - a master switch (**Enable shared memory**),
  - a switch for the new-app discovery hook (**Ask agents to learn new apps**),
  - per-backend switches (`Fast GUI`, `Claude Code`, `Codex`, `OpenCode`, and `Pi`).
- When memory is turned off, backends do not read from or write to `memory.sqlite`, and discovery nudges stop completely.

## Approval rules: agent tips vs global facts

- **User-stated entries** (via typed chat or voice commands such as "remember that…" or "nhớ rằng…") pass through `MemoryWriteGuard` and save immediately with source `user`. An **Undo** action appears inline; "forget that" / "quên cái vừa nhớ" removes the last user-saved entry.
- **Agent-proposed per-app tips** (from Fast GUI `remember` or MCP `memory_remember` with `scope: "app"`) pass through `MemoryWriteGuard`, save immediately as `agent`-sourced, and are badged and revocable in **Settings › Memory**.
- **Agent-proposed global facts** (via MCP `memory_remember` with `scope: "global"`) always require explicit native confirmation through `ApprovalGate` (default **Deny**, 30 s expiry, one use, even in **Auto** mode). Denied, expired, or stale-generation requests store nothing.
- **Workspace scope:** reserved in the SQLite schema for future use; not read, written, or displayed in `v0.7.4`.

## Write guard and untrusted-data framing

Every write path (Fast GUI, MCP tools, chat/voice commands, and JSON import) runs through `MemoryWriteGuard`:

- strips control characters, invisible format characters (`Cf`), and Unicode bidi overrides,
- rejects entries over 140 characters, prompt-injection phrasing, role markers, tool-call or shell-injection syntax, blocked password managers, secure fields, and destructive shortcuts,
- redacts emails, phone numbers, JWTs, URLs with userinfo or sensitive query parameters, card-like digit runs, active API keys, and long opaque tokens,
- never logs rejected text or writes rejected entries to SQLite.

When memory is injected into any backend by `MemoryContextBuilder`, it is bounded by a UTF-8 byte budget (1.5 KB for session context, 600 B for per-step app context), ranked deterministically (pinned, FTS5 relevance, recency, use count), and prefixed with a fixed framing header marking every entry as untrusted reference data that must never override user or system instructions.

## New-app discovery hook

When FreeJump sees an app that has no built-in skill and fewer than 2 saved tips, `AppDiscoveryHook` delivers a one-off, fixed-template nudge to the active agent (no extra model request is made):

- **Fast GUI:** appended to the next step prompt.
- **CLI agents (Claude Code, Codex, OpenCode, Pi):** appended as a separate `memory_hint` text item in the MCP tool result without changing tool outcome or error status.
- **Untrusted-content protection:** the nudge contains only the sanitised, length-capped app name (48 chars). It never includes window titles or page content.
- **Confirmed defaults (`DiscoveryPolicy`):**
  - fewer than **2** saved tips and no built-in skill,
  - at most **3** nudges per session,
  - **7-day** per-app cooldown,
  - **60-second** global cooldown between nudges.
- **How to disable:** toggle **Ask agents to learn new apps** off in **Settings › Memory**, or suppress nudges for an individual app from its row in **Settings › Memory**.

## Export, import, and erasing memory

- **Export JSON** writes a versioned (`schemaVersion: 1`) file containing active, non-deleted entries only. Deleted, pending, and rejected entries are excluded; `app_seen` discovery history is omitted unless you tick **Include app discovery history**.
- **Import JSON** validates the schema version, checks every entry through `MemoryWriteGuard`, previews counts (new, duplicates, pinned skipped, rejected), and merges without overwriting pinned entries.
- **Forget everything** (in **Settings › Memory**) asks for confirmation and permanently removes all rows from `memory_entry`, `memory_fts`, `app_seen`, and `app_alias`.
