# Zirconia on iPhone and iPad

## Open a notebook

Zirconia starts with a small, editable notebook about light. It lives in **Files → On My iPhone / On My iPad → Zirconia → Notebook**. The starter files are installed once. You can rename or remove them.

Tap the title of a note or the gem in the Files sidebar. **Open Folder** gives Zirconia access to the folder you choose in Files, including folders shared by iCloud Drive and other providers. Pick the same folder you use on Mac to work with the same Markdown. **On My Device** returns to the local notebook.

**Open File** gives access to a single file. Choose its containing folder to enable notebook search, relative links, attachments and file management. Files providers control which folders can be selected, which items are downloaded and how changes sync.

## Write and read

- Tap the pencil to create a Markdown note. Start typing after `# `. The first top-level heading sets the filename after a short pause. You can also rename an untitled note first. For example, entering `summer-light` creates the heading `# Summer Light` and keeps the `.md` extension. An existing heading stays intact. If the name conflicts with another file, Zirconia leaves that file alone.
- Tap a line to edit its markup. **Done** returns to reading. The **…** menu switches between **Live** and **Raw**, folds headings and opens Find. Notes over 1 MiB stay editable in Raw.
- In **Live**, tap **Properties** above a note with YAML front matter. Wide windows show the panel on the right. Double-tap a name or value to edit it, or touch and hold to edit or copy. Lists and nested values open as YAML. Tap **Save** to apply the change or **Cancel** to discard it. A hardware keyboard also supports Return for single-line fields and Escape to cancel.
- Tap the title and open **File Details** to edit the same properties and see the outline, backlinks and path. Tap a folder in the path to reveal it. **Edit Source** opens the YAML in Raw.
- Choose **Text** for paragraph styles or **Aa** for fonts. Swipe the formatting bar above the keyboard to reach more tools. **Customize Toolbar** lets you add, remove and reorder tools, dividers and spacers.
- Open **… → Settings** to adjust appearance, text size or Trash confirmation. Turn off **Play a sound for invalid actions** to mute editor feedback, such as pressing Delete at the beginning of a note.
- Use **Underline** or press **⌘U** on a hardware keyboard. Formatting a selection across list items leaves their markers intact. Repeat the same command to remove the style.
- In **…**, use **Zoom In** and **Zoom Out** to resize text in this window. **Reset Zoom** restores your preferred text size. After you zoom an image or turn a model, the same controls apply to that preview until you return to editing text. With a keyboard, use **⌘=**, **⌘−** and **⌘0**.
- Press **⌥⌘0** to turn a heading or list item into a paragraph. In plain text and code files, **… → Copy Link to Selection** copies a link to the selected text or the current line.
- Type `[[` for a note suggestion, `![[` for an embed or `12*8=` for a calculated answer. Tap a suggestion or accept it with Tab. Tap a task box to check it off.
- Use the magnifying glass for **Quick Open**. Type a filename, a phrase, `#optics` or `property:status=In progress`. Tap a content match to jump to the text. **Find and Replace** works in one file. **Replace in Folder** previews changes by file and match before writing.
- Touch and hold the Zirconia icon on the Home Screen to choose **New Note** or **Quick Open**.

## Tabs, windows and files

Use the back arrow at the top on iPhone or the sidebar button on iPad for Files. The paired arrows at the bottom follow the active tab's history. Tap the overlapping squares for tabs. On iPad, use **… → New Window** to open a copy of the current view. **Move Tab to New Window** transfers a tab and its editing history when multiple tabs are open.

Double-tap a file or folder name to rename it. A single tap opens the file or toggles the folder. If you leave out a file extension, Zirconia keeps the original one.

Touch and hold a file for actions such as **Open in New Tab**, **Rename**, **Add to Favorites**, **Change Icon** and **Move**. You can also swipe a row. In Files, choose **… → Select** to work with several items. Tap the first row and hold the last row for **Select Through Here**. With a keyboard, Shift selects a range and Command opens another tab. Drag a selection to move it. Drag or paste a picture into a note to save it in **Attachments**.

Edits save automatically. A clean second tab reloads saved changes. If another writer changes a file while you have unsaved edits, **Keep Editing** lets you review and copy your changes, **Reload from Disk** discards your local edit, and **Replace on Disk** writes your version over the other one.

Deleted items normally go to **Recently Deleted** in Files. When a provider has no system Trash, **… → Notebook Trash** in Files lets you restore items from the notebook's hidden `.Zirconia-Trash` folder. These files may sync with that folder.

## Tables and previews

Drag a table divider to resize a column or row. Double-tap it to fit the contents. Both gestures work inside the note and in the full grid. To fit wrapped text, set the column width first, then fit the row. In the grid, **… → Fit Table to Contents** sizes every column and row. The Row and Column menus also fit individual selections. VoiceOver offers resize actions on the headers. These sizes stay with the open table view and leave the Markdown unchanged.

| Content | Interaction |
| --- | --- |
| Tables | Tap a cell to open the grid. Edit in the formula bar or double-tap a cell. Select a range to copy, move, clear or fill it. Use the row and column controls for names, insertion, sorting and formatting. |
| Images | Pinch to zoom and drag to pan. Double-tap to alternate between fit and 2×. Tap an image to open it. VoiceOver reads the Markdown image description or wiki alias. Without a description it uses the filename without the extension. |
| Models | Drag to orbit, use two fingers to pan and pinch to zoom. A vertical swipe on an embedded model scrolls the note. Use the ViewCube to align the camera. **Home** resets the camera and **Fit** keeps the current angle. |
| Drawings | Tap a Mermaid diagram to edit the fence and see an offline preview. |
| Media and PDFs | Follow links to a time or page. Tap the audio track to jump within a clip, or drag the thumb to scrub. Touch and hold an embed for **Resize**, **Embed Settings**, or **Edit Markdown**. Clip times only affect that embed. |
| Websites | An embedded page waits for you to load it. It opens in a nonpersistent WebKit session. |

See the [writing guide](Notes.md) for the shared Markdown syntax, table formulas, search operators, link destinations and hardware shortcuts. The keyboard commands use the same modifiers on iPad and Mac. Touch controls replace desktop hover, menu bar and window controls. Multiple windows depend on the device and multitasking settings.

## Build and test

Use Xcode with an iOS 26 or later SDK and an installed simulator. The build selects the pinned Rust compiler and installs the device and host-specific simulator standard libraries. Generate the workspace from the repository root.

```sh
make workspace
open Zirconia.xcworkspace
```

Choose **ZirconiaIOS** with an iPhone or iPad destination. For a physical device, select your development team and a bundle identifier covered by your provisioning profile. Generated project edits get replaced on the next generation. Keep durable project settings in [Project.swift](../Project.swift).

| Command | Purpose |
| --- | --- |
| `make ios` | Build the Debug simulator app. Add `IOS_CONFIGURATION=Release` for the optimized app. |
| `make ios-device` | Build a Release device app without signing. It needs signing and provisioning before installation. |
| `make test-shared-ios` | Run Swift tests with the real iOS engine and SQLite. |
| `make test-ios` | Check keyboard routing inside the app and drive the UI on a simulator with isolated notebooks. |
| `make bench-ios` | Create and delete a temporary 100,000-note notebook and report [timings](Performance.md). |

The default simulator is iPhone 17. To use another simulator, find its identifier with `xcrun simctl list devices available` and pass `IOS_DESTINATION='platform=iOS Simulator,id=YOUR_UDID'` to make. Only the Debug simulator build accepts the UI tests' fixture environment variables. The in-app test uses a dedicated notebook and asks UIKit to route the registered shortcuts from the editor and back. Each UI test uses its own notebook, which stays available across relaunches during that test. A disposable simulator keeps test notes separate from other app data.
