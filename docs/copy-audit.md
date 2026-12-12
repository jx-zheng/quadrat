# Copy audit

User-facing strings in the app, the menus, the hover card, and the README. The banned list is the Anti-Slop Protocol adapted for UI copy: named feelings, hedges, weightless nouns, invented round numbers, stock phrases, plus `!` and emoji. Labels stay short. The README is the only place sentence length is varied on purpose.

Counts are occurrences in those strings.

| Check | Before | After |
| --- | ---: | ---: |
| Oops, Great, Enjoy | 0 | 0 |
| might, could, may, simply, just, easily, in many cases | 5 | 0 |
| experience, solution, seamless, powerful, insights, unlock, streamline, effortless | 0 | 0 |
| 10x or another invented multiplier | 0 | 0 |
| at a glance, all in one place, get started, take control | 0 | 0 |
| `!` in a UI string | 0 | 0 |
| emoji | 0 | 0 |
| README em dash | 0 | 0 |

The five hedge hits were `just` (1), `couldn't` (1), and `may` (3).

## Before -> after

| Before | After |
| --- | --- |
| Tip: drop any folder on the Dock icon to map just that folder. | Drop a folder on the Dock icon to map that folder. |
| Allow Full Disk Access to see everything | Allow Full Disk Access to read Mail, Messages, Safari, and Photos |
| …marks what it couldn't read. | …marks the folders it did not read. |
| Come back. Quadrat notices on its own, with no relaunch. | Return to Quadrat. It reads the setting again. No relaunch. |
| may include shared cloned data | shares blocks with other files |
| About N would be freed. … Files that are APFS clones of other files may free less than shown. | This file shares blocks with other files. Emptying the Trash frees N. |
| Space comes back when the Trash is emptied. Files that are APFS clones of other files may free less than shown. | Emptying the Trash frees this space. |
| On Disk is the space the file occupies. Logical is the size you would copy, so sparse disk images stay honest. | On Disk is the space the file occupies. Logical is the size a copy would take. A sparse disk image is large in Logical and small in On Disk. |
| A minimal, native macOS disk-usage visualizer. Pick a disk, see a squarified treemap of what is using the space, hover for the path and size, drill in, and reveal or move items to the Trash. | Quadrat draws one disk as a treemap. A rectangle's area is the bytes that file or folder uses. Choose a volume, or drop a folder on the Dock icon. |

`Layout refreshes 4×/s while scanning` stays. The scan loop sleeps 0.25 s between updates, so the rate is the one in the code, not a rounded claim.

## Snapshots whose pixels change only because of this text

- `screen-1-light.png`, `screen-1-dark.png` (the Dock sentence)
- `screen-2-light.png`, `screen-2-dark.png` (the access title, the paragraph under it, step 3)
- `screen-6-light.png`, `screen-6-dark.png` (the Trash caveat)

`screen-3`, `screen-4`, `screen-5`, and the volume, home, and drill shots do not use these strings. The hover card on screen 4 is the path and the size, not the clone line.
