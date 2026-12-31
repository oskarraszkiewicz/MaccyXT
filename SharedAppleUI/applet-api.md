# Local themes and applet API

## Themes

MaccyXT reads local JSON themes from `~/Library/Application Support/MaccyXT/Integrations/`. Set `config.json` to `{"version":1,"theme":"graphite"}` and place `graphite.json` in `themes/`. IDs are 1–64 lowercase ASCII letters, digits or hyphens, beginning with a letter or digit. Remove `theme` to use the native style. Themes are data only; MaccyXT does not execute them or send them to another app.

A theme may contain `palette` and `maccyXT` sections. Palette colors use sRGB `#RRGGBB` and roles `background`, `gradientEnd`, `opacity` (0–1), `text`, `secondaryText`, `accent`, `selection`, `border`. MaccyXT overrides are optional `panel`, `search`, `row`, `picker`, `preview` and `stack` styles; missing values retain native appearance. Measurements are in points: panel radius 8–32, search font 12–26, row font 10–24 and height 22–64, picker radius 2–20, preview font 10–28. Search/row/preview also accept standard font weights and designs. Invalid values fall back to native styling.

Config is limited to 4 KiB and a theme to 64 KiB. Use regular files (no symlinks) and atomically replace complete files. Local theme JSON works regardless of `MENUBAR_STUDIO`; the compilation condition below gates only MenuBar Studio publishing and command handling.

## Icons

Theme and applet icon references use exactly one of `symbol` (an SF Symbol name) or `asset` (a local PNG ID, resolved to `<id>.png` in `Integrations/icons/`). Optional `template` selects monochrome rendering; symbols default to template, PNGs to original colors. Publish single-frame PNGs up to 256 KiB and 512×512 px as regular files, not links. References are IDs, not paths, URLs or embedded images. Missing assets fall back to the original icon.

In `maccyXT.icons`, `application` and `statusItem` may set `size` (10–32 points), `tint` (`#RRGGBB`) and `icon`; application icons also accept up to 32 bundle-ID `overrides`. Example: `{"version":1,"maccyXT":{"icons":{"statusItem":{"icon":{"asset":"clipboard-mark"}}}}}`.

## Quick Search applets

Quick Search reads local applets from `~/Library/Application Support/MaccyXT/Integrations/applets/<id>.json`. In **Preferences → Quick Search → + → Applet Source…**, enter the ID without a prefix; remove it there to opt out. This remains available independently of Studio publishing. IDs match `[a-z0-9][a-z0-9-]{0,63}`. Use private, regular UTF-8 files up to 256 KiB, atomically replaced in their directory; symlinks and hard links are rejected. Only enable producers you trust. MaccyXT does not start them.

```json
{"version":1,"text":"3/10","icon":{"symbol":"checkmark.circle"},"search":[{"id":"copy","title":"Copy progress","copy":"3/10"},{"id":"help","title":"Help","url":"https://example.org/help"}]}
```

`version: 1` and nonblank `text` are required. Text, titles, subtitles and keywords are single-line strings up to 120 UTF-8 bytes; `tooltip` up to 1024 bytes; `percentage` 0–100. `classes` accepts up to eight 1–32 character ASCII names. `search` has up to 256 entries; each needs a unique ID and title plus exactly one of literal `copy` (1–8192 UTF-8 bytes), fixed credential-free HTTP/S `url` (max 2048 bytes), or `actionID`. Optional subtitle and up to 16 keywords are searchable; all query words must match title/subtitle/keywords ignoring case and diacritics. Payloads and clipboard are not indexed and the producer never receives the query. Results retain source order, max 12. Quick Search accepts up to 12 sources.

Optional `items` (up to 40) supplies Studio rows: `label`, `separator`, HTTP/S `link`, `form`, or `button` with `title` and `actionID`. MaccyXT Quick Search uses `search` entries only.

Selecting an `actionID` writes a private JSON response to MaccyXT's `~/Library/Application Support/MaccyXT/Integrations/outbox/<uuid>.json`:

```json
{"version":1,"id":"e210088e-f80a-4604-ad00-b948158cae1a","sourceID":"applet:goal","actionID":"increment","submittedAt":"2026-12-10T12:00:00Z"}
```

Outbox directories are owner-only (0700), files 0600. Responses are same-user plaintext, not authenticated. Validate version, source, UUID and action allowlist; deduplicate by UUID. Treat values as data, never shell code.

## MenuBar Studio bridge (optional)

MaccyXT publishing and command handling are available only when the Maccy target is compiled with the `MENUBAR_STUDIO` Swift condition (off by default), and publishing also requires the user's **Publish MaccyXT menu for MenuBar Studio** opt-in in Quick Search settings. This flag does not affect local theme JSON or local Quick Search applet sources.

With both enabled, MaccyXT writes `~/Library/Application Support/MenuBar Studio/Integrations/applets/maccyxt.json`; it contains history/pin titles and snippet, script and shortcut names. Studio must separately enable `maccyxt`. Turning publishing off removes the snapshot. Selecting a published action writes to the Studio integration outbox; MaccyXT checks every two seconds and performs only published actions. IDs resolve against current items, so stale snapshots can be rejected. Outbox files are plaintext for the same user, not authenticated; only use trusted local integrations.
