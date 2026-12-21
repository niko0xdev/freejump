# Skill Packs

FreeJump ships with 11 built-in macOS app skills (`Slack`, `Mail`, `Messages`, `Google Chrome`, `Safari`, `Arc`, `Notes`, `Finder`, `Calendar`, `Terminal`, and `Visual Studio Code`). You can extend or share static app knowledge without modifying FreeJump by importing or authoring **JSON skill packs**.

Skill packs are strictly **data-only**: they never contain code, shell scripts, or executable commands.

## Where Packs Live

FreeJump loads validated `.json` skill packs from:

```text
~/Library/Application Support/FreeJump/skills/
```

Built-in skills take precedence on conflict unless a user pack explicitly sets `"overrideBuiltIn": true`.

## Format

```json
{
  "schemaVersion": 1,
  "id": "linear",
  "appName": "Linear",
  "bundleIdentifiers": ["com.linear"],
  "aliases": ["linear"],
  "shortcuts": [
    "cmd+k (Command palette)",
    "cmd+f (Search issues)"
  ],
  "playbook": "Read visible issue titles and statuses immediately before clicking. Use cmd+k to jump directly to a project or issue ID.",
  "overrideBuiltIn": false,
  "author": "community"
}
```

### Validation & Safety Limits

Every pack loaded or imported is checked by `AppSkillPackValidator`:

- Maximum file size: `8192` bytes
- `playbook`: non-empty, maximum `600` characters
- `shortcuts`: maximum `12` entries, each validated through `MemoryWriteGuard` (must use `cmd+`, destructive shortcuts refused)
- `aliases`: maximum `10` entries
- `bundleIdentifiers`: maximum `5` entries
- Blocked apps (password managers and macOS auth agents) are refused
- Prompt-injection patterns, secrets, and executable markers (`#!/`, `osascript`, `curl `, `wget `, `<script`, shell code fences) are refused

## Managing Packs in FreeJump

Open **Settings › Memory**:

- **Promote to skill**: converts learned tips and shortcuts for an app into a reusable skill pack JSON file.
- **Import / Export**: import community `.json` packs (validated before saving) or export your own packs to share.

## Contributing a Skill Pack

1. Export or author a validated `.json` pack following the schema above.
2. Verify it passes `swift test --filter AppSkills`.
3. Open a pull request describing the macOS app name, bundle identifier, and verified shortcuts.
