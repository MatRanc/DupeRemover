# Selection options

Status: approved 2026-12-15

## Why

"Select all but first" doesn't say what "first" is, and it is the only bulk
choice. A user asked for first/last/largest/smallest/newest/oldest. It also acts
on every group at once, which suits identical copies but not large Similar groups.

## Design

**Top menu, all groups.** "Select all but first" becomes a **Select all extras** menu:
Keep oldest, Keep newest, Keep largest file, Keep smallest file. Choosing one
replaces the whole selection, as the button does today.

**Group menu, one group.** The same menu, named **Select extras**, sits beside Compare in each group header
under an "In this group" heading, and changes only that group. After a divider it ends
with **Clear selection**, disabled when nothing in the group is selected.
A size option is disabled when no group it covers can use it (see Rules).

**Keep only this, one photo.** Selects every other photo in the group and
deselects this one. On the Mac it is a button shown when hovering over a row, and
also in the row's right-click menu. On iPhone and iPad it joins the existing
long-press menu. Hidden when the photo is already the only one kept.
There is no Keep badge.

**Clear selection, all groups.** The top button keeps its name on the Mac; "Clear" on
iPhone and iPad becomes "Clear selection". The same words are used in the group menu on
purpose: the location gives the scope, and it is one familiar phrase to learn.

**Mac rows and headers.** The size appears once, in a column at the right edge: not in
the group header and not in the subtitle. Preview is a magnifier with a plus (the same
symbol as zoom in Compare) and Show in Finder is a folder. Group actions are small filled
buttons. Each header is a
neutral tinted band, edge to edge, the same pinned or not; it replaces the line after a
group's last photo. Every photo has 8pt above and below it, which List
cannot do, so the Mac uses a lazy stack with pinned headers. iPhone and iPad keep List. The layout and density are otherwise unchanged.

**iPhone layout.** Select all extras and Clear selection sit above the Delete button in the
bottom bar. In group headers Select extras keeps its text, Compare becomes an icon (with
its accessibility label), and the "MB each" text is dropped so it all fits. iPad and Mac
keep the "Compare" label.

## Rules

- Groups are already sorted by creation date, so first is oldest and last is newest.
  Those two requested options are covered by Keep oldest and Keep newest.
- Ties keep the oldest.
- If any photo in a group has an unknown size (`byteSize == 0`), the size options
  leave that whole group unselected instead of guessing.
- Every Keep option leaves exactly one photo unselected in each group it selects from.
- All selection controls are disabled while scanning, as today.

## Approaches considered

- **A. Select extras menu:** simple and familiar. **Picked**, plus "Keep only this" from C.
- **B. Persistent keep rule:** clearest, but preselects photos for deletion and goes
  stale after manual changes.
- **C. Pick the keeper:** good by eye, but had no group menu. Its Keep badge was rejected.

## Not included

Remembering the last choice, automatic selection after a scan, combined rules.

## Touches

`Scanner.swift` (selection logic), `ContentView.swift` (both menus, clear buttons),
`Views.swift` (row action), `ScanPipelineTests.swift`, and the "Select all but first"
wording in the README and both App Store listings.
Tests cover each option, ties, unknown sizes, and that group actions leave other
groups alone.

## Added during polish (Mac)

- The status bar shows the selection on the right: "18 selected · 12.4 MB", or "at least"
  when an iCloud original has no known size.
- A path that doesn't fit drops the part its group shares: "…/Germany/contract_scans".
  Hovering shows the full path.
- Minimum window width is 760, so the matching row always fits.
- A group with an undated photo can't be judged by Keep oldest or Keep newest, the same way
  an unknown size rules out the size options. It ends up with nothing selected.

## Deletion safety

- Overlapping folders list each file once.
- Deleting skips a group when none of the photos being kept is still there unchanged, and
  skips a selected file that changed since the scan. An alert says so.
- An edited library photo is compared as edited, and a Live Photo or RAW pair is not
  identical to a plain still.
