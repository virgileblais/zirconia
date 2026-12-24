# Writing in Zirconia

Choose **Open Folder** (⌘O) or **Open File** (⇧⌘O). You can use a local folder or one managed by iCloud Drive, Dropbox or another storage provider. Zirconia writes changes back to the original files automatically. Sync, recovery and version history belong to your provider.

## Names, folders and tabs

**⌘N** creates `untitled-1.md` or the next available number and places the cursor after `# ` in the editor. Type a title, then press Return to continue writing. **⇧⌘N** creates a folder and selects its name in the file tree. Press Return to accept a folder name or Escape to keep the current one. To rename an existing item, use **Rename** in the context menu, **⌘R** for the current file, or **F2** on a selected row.

Adding or changing the first top-level H1 in a Markdown or MDX file updates the filename after a short pause. For example, `# **Prism** / fire` becomes `prism-fire.md`. Zirconia lowercases the heading, joins words with hyphens, and keeps the file extension. Headings inside quotes, lists and code blocks do not name the file. An empty first heading or an existing destination leaves the name unchanged. Opening a note, editing only its body or running folder replacement does not rename it.

Drag a file or directory onto a folder to move it. Drop it on the background of the tree to return it to the root. Icons, favorites and navigation history follow the move. Links inside other files keep their original text. Right-click the item and choose **Change Icon…** to pick a symbol, emoji or color. Use **Choose Image…** for an SVG, PNG, or another image supported by macOS. Zirconia keeps a small copy in this Mac’s preferences. Moving the original image leaves your icon intact. **Reset** restores the default. The sort button beside **Files** orders each directory by name, file type, date created or date modified. Choose the direction from the same menu.

Click a folder in the top-left breadcrumb trail to reveal it in the sidebar. The trail contains only parent folders inside the open folder, so it stays empty for files at the root. To pin a file, right-click it and choose **Add to Favorites** or press **⌘D** while reading it. **File → Favorites** lists all your pinned files.

Command-click or middle-click a file in the tree to open it in a new tab. **⌘T** creates a blank tab in the same folder. Use **Window → Move Tab to New Window** to split a tab out. **⌥⌘N** duplicates the current view in a second window. Each tab keeps its own selection, navigation and undo history. Use **⌘O** to change folders in the active tab.

Right-click a file or folder and choose **Move to Trash…** or press Delete on a selected file-tree row. The sheet names the item and defaults to **Cancel**. When the active file is removed, its tab stays open. Use **Back**, **⌘[**, or the mouse’s Back button to return to the previous available document.

When two tabs show the same note, changes automatically appear in a clean tab. If there are competing changes, choose **Keep Editing**, **Reload from Disk** or **Replace on Disk**. Keep Editing preserves the version in your editor while you review it. Copy any material you want to keep before choosing which version to use.

## Editing

**Live** shows formatted Markdown and reveals the source on the active line. **Raw** shows all the source, including YAML front matter. SVG, text OBJ, text STL and RTF files use the same switch between the rendered view and source. Binary files stay in Live. MDX components remain text. Documents above 1 MiB use Raw with visible-range coloring.

The **Text** menu switches between a paragraph and six heading levels. Block Quote has its own button. The list menu offers bullet, numbered and checkbox lists. The toolbar also includes superscript, subscript and Mermaid. In Live, click a checkbox to toggle its Markdown marker.

Open **View → Customize Toolbar…** or **… → Customize Toolbar…** in a Markdown or MDX note. Drag a labeled button from the panel onto the formatting bar. The insertion line shows where it will go. Add **Divider** for a vertical line or **Spacer** for a gap. You can use either more than once. **Horizontal Rule** inserts `---` in the note.

Drag a button, divider or spacer along the bar to reposition it, or drag it off the bar to remove it. In a narrow window, move the drag to either end to scroll the strip. Choose **Restore Defaults** to reset the layout or **Done** to close the panel. Changes apply immediately across windows on this Mac. The **…** menu holds commands that no longer fit.

- Copy or cut a complete formatted span in Live to include its delimiters. Selecting just part of a word copies that part. Select the `###` on an active line to copy the literal markers. Raw always copies the selected source.
- Select text, then type `**`, `_`, `~~`, `==`, `^`, `~` or a backtick to wrap it. Write `H~2~O` for a subscript and `x^2^` for a superscript.
- Click the highlighter for yellow. Right-click for a different color or **Remove Highlight**. The same highlight can cross line breaks. Syntax includes `==yellow text==`, `==blue:words==` and `==#A3CEFF:words==`. Other colors include green, orange, pink and purple.
- Return continues a list. Tab and Shift-Tab change the nesting level. Click a task box to toggle it. Use the width button in the top row to expand the writing area.
- Use the toolbar arrows, the **Go** menu or your mouse’s Back and Forward buttons to revisit notes. Opening a different file after going back clears the forward history.

| Action | Shortcut |
| --- | --- |
| New note / folder | ⌘N / ⇧⌘N |
| Open folder / file | ⌘O / ⇧⌘O |
| New tab / window | ⌘T / ⌥⌘N |
| Previous / next tab | ⇧⌘[ / ⇧⌘] |
| Close active tab or window | ⌘W |
| Quick Open / rename current file | ⌘P / ⌘R |
| Search folder / current file | ⇧⌘F / ⌘F |
| Find and replace in file / folder | ⌥⌘F / ⇧⌥⌘F |
| Next / previous match | ⌘G / ⇧⌘G |
| Switch Live / Raw | ⇧⌘E |
| Toggle full page width | ⌃⌘W |
| Insert link / embed | ⌘K / ⇧⌘K |
| Copy link to selection | ⌥⌘C |
| Follow link at cursor | ⌘Return |
| Navigate back / forward | ⌘[ / ⌘] |
| Toggle the current section | ⌥⌘← |
| Fold / unfold all | ⇧⌥⌘← / ⇧⌥⌘→ |
| Toggle sidebar / formatting bar | ⌥⌘S / ⇧⌘T |
| Bold / italic / inline code | ⌘B / ⌘I / ⌘E |
| Strikethrough / highlight | ⇧⌘X / ⇧⌘H |
| Heading levels 1–6 | ⌘1 through ⌘6 |
| Task list / table | ⇧⌘L / ⌥⌘T |
| Undo / redo | ⌘Z / ⇧⌘Z |

## Searching a folder

**⌘P** searches names and paths. **⇧⌘F** searches the index of names and content. Use uppercase operators. `NOT` binds first, then `AND`, then `OR`. A space between terms implies `AND`. Add parentheses to group alternatives. Quoted phrases keep punctuation and accents and ignore case.

| Query | Finds |
| --- | --- |
| `optics prism` | Both word prefixes |
| `"red glass"` | Those two words together, with a space |
| `(quartz OR prism) AND light NOT draft` | Quartz or prism, plus light, excluding draft |
| `after:01-01-2026 before:02-01-2026` | Files modified on January 2 through 31, local time |
| `"light changes" AND #optics` | That phrase in files tagged optics |
| `#optics` or `tag:optics` | An inline hashtag or an item in `tags` or `tag` front matter |
| `property:status` | Notes with a top-level YAML status key |
| `property:status=In progress` | Notes with that exact value |

The date format is `MM-DD-YYYY`. Both boundaries exclude the named day. The index reads the first 4 MiB of eligible text files. Search results appear during indexing, up to 150 at a time. Use **File → Refresh Index** if a provider delays file change notifications.

## Find and replace

Use **⌥⌘F** for the current file. **Aa** matches case and **Word** restricts matches to whole words. Use Return or Shift-Return in the search field to move. In the replacement field, Return replaces the current match and advances. **Replace All** makes a single undoable edit. Escape returns to the note.

| Mode | Find | Replace with | Example result |
| --- | --- | --- | --- |
| Text | `draft` | `review` | `draft` becomes `review` |
| Regex | `item-(\d+)` | `part-$1` | `item-07` becomes `part-07` |
| Glob | `item-??` | `part-$1$2` | `item-AB` becomes `part-AB` |

Regex uses Rust regular expressions with multiline anchors. Lookaround and pattern backreferences are unsupported. In content globs, `*` spans zero or more characters on one line, `?` spans one and `[a-z]` selects a range. Backslash escapes a wildcard. Each wildcard or class captures its match. In Regex and Glob replacements, `$0` refers to the full match, `$1` to the first capture, `${name}` to a named capture, `$$` to a dollar sign, `\n` to a line break and `\t` to a tab.

For multiple files, press **⇧⌥⌘F** or right-click a directory and choose **Find and Replace in Folder**.

1. Choose a content mode. Use comma-separated file globs in **Include** and **Exclude**. A bare `*.md` matches any depth. A slash anchors the mask at the open folder, as in `Research/**/*.md`. Use `Archive/` to omit a root directory or `**/draft*` for drafts anywhere.
2. Choose **Preview**. Check and uncheck files, then use the arrows beside the path to review individual matches. The open button jumps to the match. An empty replacement removes matched text.
3. Apply the checked files on this page. A page holds up to 500 candidates and aims to keep staged text and original bytes within 64 MiB. The arrows above the file list move between pages. **Undo Changes** is available until you change pages or close the sheet.

Each write rechecks the on-disk bytes. This also applies to Undo. Conflicting files, mixed line endings, cloud-only files and files above 16 MiB are skipped. Click **Details** to review issues. Edits apply to each file independently.

## Mermaid diagrams

Click the **Mermaid Diagram** button on the formatting bar or choose **Format → Insert Mermaid Diagram** in Markdown or MDX. You can also write a fenced `mermaid` block.

```mermaid
flowchart LR
    A[Capture] --> B{Review}
    B --> C[Publish]
```

Click a rendered diagram to edit the entire fence in the note. Move the caret outside the block to render it again. A syntax error appears in place of the diagram and you can click it to correct the source. The toolbar wraps selected text or inserts a selected example. The local renderer limits source to 100 KB and 1,500 edges.

## Links that travel with your files

Start typing `[[` or press **⌘K** to search. Select a file with Return. Use **⌘Return** to enter a custom target. The picker also accepts HTTP and HTTPS addresses. A leading slash in a wiki link anchors it at the root of the open folder. Ordinary paths resolve relative to the referring note, then at the root. A bare name also searches the index for the shortest matching path. Use explicit paths when names repeat.

| Destination | Markdown |
| --- | --- |
| File and display text | `[[/Research/Refraction.md\|Refraction]]` |
| Heading | `[[The color of light#At the workbench]]` |
| Heading that looks like a cell address | `[[Experiment#heading=CO2]]` |
| Heading in the same file | `[[#Observations]]` |
| Block by its opening words | `[[Experiment#block=first-reading|First reading]]` |
| Block with a trailing `^setup` ID | `[[Experiment#^setup]]` |
| Sentence or selection | `[[Experiment#text=White%20light]]` |
| Source line | `[[Experiment#L12]]` |
| Table row, column, or cell | `[[Notes#row=3]]`, `[[Notes#col=B]]`, `[[Notes#C3]]` |
| Cell in the second table | `[[Notes#table=2&cell=B3]]` |
| Timestamp | `[[Recording.m4a#t=1:15]]`, `[[Film.mov#t=42]]` |
| PDF page | `[[Report.pdf#page=4]]` |

**Copy Block Link** uses the line’s first eight words and adds an occurrence number for duplicates. Copying leaves the source untouched. Changes to those words can break the link. For a permanent name, add a trailing ID such as `^setup` in Raw. Live hides these IDs outside the active line. A link to selected text finds the first matching string in the destination. Table coordinates are positional and can change after sorting. Moving or renaming a file keeps the existing link text in other notes.

## Embeds and callouts

Put an embed on its own line. Use a corner handle to resize it. The hover controls open it separately, edit the source, or set dimensions and clip times. For audio, hover over the player and click **…** for these actions. The chain icon copies a link to the current playback time. A web embed loads only after you click **Load Website**.

Drag in a file or paste a screenshot with **⌘V**. Zirconia saves pasted images and external files in **Attachments** inside the open folder. Files already in the open folder are linked in place. Undo removes the inserted Markdown and leaves the attachment available for other notes.

```markdown
![[/Attachments/Dispersion.svg|640]]
![[Preview.mp4#t=10,22|640x360]]
![[Conversation.m4a#t=31,47|480]]
![[/Attachments/Prism.obj|540x280]]
![[Report.pdf#page=4|620x500]]
![[https://example.com|600x360]]
![Alt text|560](images/photo.webp)
```

Playback bounds are local to the embed and leave the underlying audio or video unchanged.

For OBJ and STL, click inside an embedded model to focus it before using the scroll wheel. The controls follow [Fusion’s mouse navigation](https://help.autodesk.com/cloudhelp/ENU/Fusion-GetStarted/files/GUID-878489CD-3A23-4303-8450-C2F4F8E410B1.htm).

| Action | Mouse or keyboard | Trackpad |
| --- | --- | --- |
| Pan | Drag the middle button | Two-finger scroll |
| Orbit | Shift and drag the middle button | Shift and two-finger scroll |
| Zoom around the pointer | Scroll the wheel or Control-Shift and drag the middle button | Pinch or Option-scroll |
| Fit the model | Double-click the middle button or press F6 | Click Fit |

Drag the orientation cube to orbit, click a face for a standard view or use Home to reset the camera.

```markdown
> [!tip|lightbulb.fill|#42718A] Keep the angle fixed
> Measure **both** angles from the same normal.
```

The optional fields after the type specify an SF Symbol or emoji, then a color. Basic callouts such as `> [!warning] Title` have built-in colors and icons.

## Tables

Double-click a cell or press **F2** to edit its value or formula in place. Typing with a cell selected replaces its contents. Double-click a column heading to edit its name. The first data row is row 1.

- **Return** commits the cell and inserts a row below it. **Tab** moves forward and adds a row after the last cell. **Shift-Tab** moves back. Use the arrow keys to move between cells.
- **Escape** cancels an edit. Press it again to leave the table. Clicking elsewhere ends the selection.
- Drag a row number or column heading to reorder the table. Direct formula references follow the moved cells. Right-click the row, column or cell for commands such as inserting, deleting, sorting, filling or copying a link.
- **⌘V** pastes a rectangular block of tab-separated data, including spreadsheet formulas. The table expands to fit. **⌘C** copies calculated values for the selected cell, row or column.

```markdown
| Item | Count | Price | Total |
| :--- | ---: | ---: | ---: |
| Prism | 2 | 12 | =B1*C1 |
| Board | 1 | 3 | =B2*C2 |
<!-- zirconia:format D >= 20 green -->
```

Formulas support arithmetic, parentheses, percentages, comparisons, ranges, `SUM`, `MIN`, `MAX`, `COUNT`, `AVERAGE` / `AVG`, `ROUND`, `IF`, `ABS`, and `SQRT`. For example, use `=ROUND(AVERAGE(C1:C5),2)`. Calculations are numeric and local to a table. Cycles, out-of-bounds references, division by zero, and overly complex expressions show an error in the cell.

**Fill Down** and **Fill Right** repeat a literal, extend a numeric sequence, or adjust relative formula references. Lock a row with `B$2`, a column with `$B2`, or both with `$B$2`. Sorting uses calculated values and moves relative references with each row. Inserting or deleting rows and columns updates references, including locked ones. A direct reference to a deleted cell becomes `#REF!`. A range shrinks when a member is deleted. `IF` evaluates only the chosen branch, so `=IF(B1=0,0,C1/B1)` safely handles a zero denominator.

Conditional formatting rules live in HTML comments immediately below the table. Later matching rules take precedence. Raw mode preserves direct access to the pipe table and its comments.
