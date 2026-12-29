# UltraStar Worldparty 26.12 Haku Edition – Keyboard Reference

## Global Keys and Input Dispatch

Every key event passes the following steps **before** a screen sees it, in this order:

1. **Debug console toggle**: **`~`** or **`^`** (caret) toggles the in-game log console – only when Debug is on.
2. **Left Alt + Enter**: toggle **fullscreen**, save the ini, and drop the key (no screen sees it).
3. **Keypad Enter** is remapped to normal **Enter**.
4. **Input is dropped while a screen change is in progress** (i.e. during the fade to the next screen).
5. **Print Screen**: saves a **screenshot** to the screenshot folder – from anywhere, even when a popup is open.
6. **Popups have priority.** If one of these is visible, it gets the key and the screen underneath gets nothing.
7. If the **debug console** is open, it consumes **Page Up / Page Down** (scroll 3 lines), **Home** (oldest line),
     **End** (newest line) and **Ctrl + Delete** (clear the log). Other keys fall through to the screen.
8. The key is passed to the **current screen**.
9. **F11** (only if not "suppressed" by the console): toggles **borderless fullscreen** – but only while the window mode
   is not true fullscreen. The setting is saved.
10. **F12:** **quits the program immediately** from any screen (not while the console is open).

---

## Main Menu

| Key | Action |
|---|---|
| **R** / **r** | Reload songs: rescans the song directories and rebuilds the song database (`ReloadSongs(false)`). Works regardless of focus. |
| **F5** | Same as R. |
| **←** / **→** | Focus previous / next button. |
| **↑** / **↓** | Move one **row** up / down (`InteractMainPrevRow/NextRow`, 3 buttons per row). |
| **Enter** | Activates the focused button (see below). |
| **Esc** / **Backspace** | `ParseInput` returns `false` → the main loop calls `DoQuit` and the program ends (no confirmation). |

---

## Song Selection

The most complex screen. Terminology: **Free-list mode** = mode is *Normal*, *Party-Free* or *Party-Tournament*
(not *Party-Classic* and not *Medley*). Many keys only work in that mode. A **category** entry is a "tab"
(song group) shown in the list when tabs are enabled.

### Text entry / search

| Key | Action |
|---|---|
| **Any printable character** | If free-list mode and the search box is **active**: appended to the search text (max. 25 chars) and the list is filtered live. |
| **Backspace** | If search is active: delete last character of the search text. Otherwise behaves like **Esc**. |
| **F3** | Toggle the search box (clears the text when toggled). |
| **J** | Opens the search box, like F3 – only while the search is closed (free-list mode, no Ctrl/Alt). Once the search is open, J is typed as a normal letter; close with F3 / Esc / Backspace. |
| **P** | Same as **F10** (opens the song menu, see below); F10 still works. **Normal mode only** (not in party modes) and not while the search box is open (P is typed into the search then). |

### Quick jump (free-list mode)

| Key | Action |
|---|---|
| **Left Ctrl + letter/digit (A-Z, 0-9)** | Jump to the next song whose **title** starts with that character (searches forward from the current song, then wraps to the beginning). |
| **Left Alt + letter/digit (A-Z, 0-9)** | Same, but by **artist**. |

### Navigation (free-list mode)

| Key | Action |
|---|---|
| **↓ / →** | Next song (step = 1 for →; for ↓ the step is one *row* = number of columns when the cover grid has several rows *and* columns, otherwise 1). Wraps from the last song to the first. |
| **↑ / ←** | Previous song (analogous). Wraps from the first to the last. |
| **Page Down** | Advance by one page (`columns × rows`), stops at the last song (no wrap). |
| **Page Up** | Go back by one page, stops at the first song (no wrap). |
| *Tab mode special case* | If tabs are on (`Ini.Tabs = 1`), you are not in the "-2/-3" special lists, and the navigation axis has only one row/column (↑↓ with 1 row, ←→ with 1 column), then the keys **rotate through categories** instead: on a category entry → enter that category; otherwise next/previous category (wrapping). |

In *chessboard* song-menu mode, repeated scrolling is slowed down.

### Selecting / leaving

| Key | Action |
|---|---|
| **Enter** | Closes any message. On a **category**: opens it. On a **song**: depends on mode – see table below. |
| **Esc** | If search is active → closes search (acts like F3). Otherwise closes any message and then: *Party-Classic* → confirmation popup "end party", then main menu; *Party-Free* → party "new round" screen; *Party-Tournament* → tournament rounds screen; *Normal/Medley* → if inside a category go back to the category overview, else main menu. |
| **Backspace** | Delete search character if search is active, else same as Esc. |

### Function keys and other keys

| Key | Action |
|---|---|
| **1 / 2 / 3** | *Party-Classic only:* use a **joker** of team 1 / 2 / 3 (if that team has jokers left): picks a random song and uses up one joker. |
| **F2** | *Normal mode, duet song only:* toggle the display of the duet singer names. |
| **F3** | Show / hide the search box. |
| **F4** | *Free-list mode:* select a **random song**. With **Left Shift + F4**: random **category** first (only when tabs are on), then a random song in it. |
| **F5** | *Free-list mode:* reload songs (leaves search/category first, returns to the main menu and rescans). |
| **F6** | *Free-list mode, on a song (not a category):* online update of the scores (opens the score-download popup). With **Ctrl** a different mode is passed to the popup. |
| **F7** | Toggle **voice removal** (karaoke effect) and restart the preview. |
| **K** | Same as **F7** (voice removal). **Normal mode only** and not while the search box is open (K is typed into the search then). Ctrl/Alt+K still jump to a title/artist starting with K. |
| **F10** | Open the **song menu**. Which menu depends on the situation: *Party-Classic* → party menu; *Party-Free/Tournament* → free party menu; otherwise: on a category → sorting menu; in the "-2" list → song menu; in the "-3" list (playlist) → playlist menu; **Alt+F10** → sorting menu; **Ctrl+F10** → "load playlist" menu; plain **F10** → main song menu. |

---

## Singing

| Key | Action |
|---|---|
| **R** | **Restart** the song from its start position: resets all player scores, restarts the lyrics/score display. *Disabled in medley mode.* |
| **P** or **Space** | Pause / resume. |
| **V** | Cycle the background: video → visualization → song background image (only if the song has one) → video … Also turns the webcam off. |
| **W** | Toggle the **webcam** background. If no webcam is found an error popup is shown. |
| **T** | Cycle the time display mode (the choice is saved to the ini file). |
| **S** | **Skip the intro**: if the song is more than 6 seconds before its first note, jump to 5 seconds before it. |
| **Tab** | Visualization: jump to a random position (new preset). Webcam: next webcam effect (0-10, wraps to 0). |
| **Esc** / **Backspace** | End the song (in medley mode this ends the whole medley) and fade out to the next screen. |

---

## 4.9 Jukebox

Two states matter: **song list visible** and **search mode**.

### In search mode (list visible)

* Any printable character is appended to the search filter (the list is filtered live) – so letters such as P, S, W
  are *typed*, not interpreted as shortcuts.
* **Backspace**: delete last character; if the filter is already empty, leave search mode.

### Letter shortcuts (when **not** in search mode)

| Key | Action |
|---|---|
| **V** | Cycle video → visualization → song background image (if any) → video (turns webcam off). |
| **W** | Toggle webcam (error popup if none). |
| **J** | Toggle song search. If the list is hidden, it is shown and search is switched on. |
| **S** | Skip intro (same rule as in the singing screen). |
| **P** | Pause / resume. |
| **R** | With list visible: shuffle the song list. |
| **T** | Cycle time display mode (saved to ini). |

### Other keys

| Key | Action |
|---|---|
| **Shift (left) + A** | Cycle aspect ratio: crop → stretch → letterbox → crop. |
| **Ctrl (left) + L** | Show / hide lyrics. |
| **O** | Open jukebox options overlay (not while searching in the list). |
| **Ctrl (left) + S** | With list visible: change list order (`ChangeOrderList`). |
| **Ctrl (left) + X** | Toggle "repeat song list". |
| **Ctrl (left) + F** | With list visible: toggle search. |
| **Ctrl (left) + R** | With list visible: random order (shuffle). |
| **Space** | Pause / resume (unless searching). |
| **Tab** | Visualization: random position / new preset. Webcam: next effect (0-10, wraps). |
| **Enter** | With list visible: leaves search mode and **plays the selected song**. |
| **← / →** | With list **hidden**: previous / next song in the list. |
| **↑ / ↓** | List hidden → shows the list. List visible → moves the selection. **Left Ctrl + ↑/↓** additionally **moves the selected song** up/down in the play order (the selection follows). Holding Shift or Alt suppresses the selection move. |
| **Page Up / Page Down** | Scroll the list by 10 entries. |
| **Delete** | With list visible: confirmation popup to remove the selected song from the jukebox list. |
| **Esc** | List visible → hide list. Otherwise → confirmation popup "end jukebox". |
| **Backspace** | In search mode: delete character / leave search. Otherwise: confirmation popup "end jukebox" (even when the list is visible but not searching). |
