# Game Icons Studio v6.63 — reliable shortcut icons and quiet completion

## Fixed
- Completing an icon-update run no longer opens an Explorer window automatically. Folder browsing remains under the user's control.
- ICO validation now checks directory structure, resource boundaries and embedded PNG/DIB image data before an icon can be applied.
- Native Internet Shortcut updates verify that the original launch URI is unchanged and that the persisted IconFile points to the same valid ICO bytes.
- Internet Shortcut files without a BOM are read and written using the active Windows ANSI code page rather than .NET's UTF-8 default. UTF-16LE with a BOM is used when the icon path cannot be represented in that code page.
- Explorer receives an item-specific Shell refresh notification after successful normal and administrator-approved icon updates, reducing stale cached shortcut icons.

## Regression coverage
- Verifies that a truncated ICO is rejected and real PNG-backed ICO entries are accepted.
- Exercises Just Cause 3.url with steam://rungameid/225540 in a Unicode OneDrive/Masaüstü/games test path.
- Checks that Windows' native INI profile reader resolves the Unicode IconFile path exactly.
- Confirms that finishing an icon-update run does not open Explorer.

## Preserved behavior
- The Steam launch URI and existing shortcut targets, arguments and working directories remain unchanged.
- Existing icon backup, Undo / Restore, administrator retry, shortcut discovery and artwork workflows remain available.
- No game executables or installed game data are modified.
