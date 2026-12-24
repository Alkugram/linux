# Skins

A skin changes the shape of the whole window: sizes, colours, icons and how the common parts (cards, rows, switches, …) are drawn.
The Mac's design is what AlkuGram draws without one. Settings ▸ Appearance ▸ Skin picks a skin, adds a folder or removes one that was
added; AlkuGram then restarts, because every screen is compiled with the skin. `Skin.swift` reads them, `Screens.swift` puts them on.

AlkuGram's own Linux and Windows skins (`Sources/AlkuLoom/Skins`) are empty drafts so far: `--skin windows` starts one, Settings does
not offer them until `"draft": true` is taken out of their `manifest.json`.

## A skin is a folder

The format is number 2 of telegram-macos' own skins (its `docs/loom/skins/architecture.md`). Theirs do not fit here as they are: they
name components and sizes of a newer Loom.

| File | What it holds |
|---|---|
| `manifest.json` | `formatVersion` (2), `id` (small letters, digits, dashes), `name`, `author`, `version`, `platform`, `extends` (another skin's id), `draft` |
| `style.json` | `tokens`: sizes of the prelude by name (`cardCornerRadius`, `listRowHeight`, …); `fontFamily`; `window.buttons`: `left` or `right` |
| `palette.json` | `loom` (colours as documents name them) and `native` (the palette's fields), each `{"day": "#rrggbb", "night": "#rrggbb"}` |
| `theme.json` | `icons`: the palette colour an icon of one layer is tinted with, by the icon's name |
| `icons/` | `<name>.png` and `<name>@2x.png` in place of ours |
| `components/<Name>.loom` | One component of `Mac/Loom/prelude.loom` drawn another way |

Everything but `manifest.json` may be left out. Monochrome themes keep their own colours, and an accent the user picked wins over the skin's.

## Components

    component Card(trailing = 1) {
        VStack(spacing: 0) { BuiltIn() }.padding(v: 3)
    }

The parameters and their defaults stay as in the prelude. `BuiltIn()` is the component as it was: the Mac's, or the extended skin's.
A component only draws. One that asks a library for data, handles events of the view's life or sends an event the Mac's never sends is
refused; the reason is printed at the start.

## What a bad skin costs

- A size, component or icon that does not fit is left out and named on standard error; the rest is worn.
- A screen that does not compile with the skin is drawn with its sizes only, then as on the Mac.
- A skin the user added gives sign-in, passcodes, sessions, money and recovery its sizes only, never its components.
- When the run before crashed right after its start, the skin is taken off.
- Folders with links, very large files or a missing parent are not added.

## Making one

    alkugram --demo --skin ~/my-skin

wears a folder from where it is, over invented chats. Start with `style.json`, then one component at a time. `SkinTests` checks the
rules above and that AlkuGram's own skins fit the prelude; `scripts/linux/start-check.sh` starts the client with a saved skin, a broken
one and one that is gone.
