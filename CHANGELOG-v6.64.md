# Game Icons Studio v6.64 — ICO generation hotfix

## Fixed
- Corrected the ICO validation change introduced in v6.63. The deep GDI+ image decoder could reject valid PNG-backed multi-size ICO output during the build phase, which prevented icons from reaching the shortcut apply phase.
- ICO validation now checks the container signature, directory size, entry resource bounds, PNG headers/dimensions and legacy DIB headers without re-decoding every embedded image in the batch hot path.
- Generated staging files now use the explicit .ico extension before being published to the immutable Icons cache.
- Failure diagnostics now display the actual running application version. The stale hard-coded v6.58 label has been removed.

## Regression coverage
- The Windows test now creates a source image, runs the same ConvertTo-Ico function used by the program to generate all six icon sizes, validates the staged file and calls Publish-ContentAddressedIco.
- The test confirms the published ICO exists and remains structurally valid.
- The Just Cause 3 Steam .url and Unicode IconFile regression tests remain in place.
- The test still rejects truncated ICO containers.

## Preserved behavior
- The v6.63 automatic Explorer-window suppression remains in place.
- Internet Shortcut URI, shortcut targets, arguments and working directories are preserved.
- Existing icon backups, Undo / Restore and launcher discovery are unchanged.
