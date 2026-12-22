# Writing in Zirconia

Open any folder with **⌘O**. Files stay where they are. The Fieldbook that opens on first launch is a writable copy under `~/Library/Application Support/Zirconia/Fieldbook`. You can return to it from the folder menu.

## Working in several windows

Choose **File → New Window** (**⌥⌘N**) to open the current folder and file in a second window. It starts at your selection with its own navigation history, undo stack and layout. To compare two files, right-click the other file in the sidebar and choose **Open in New Window**.

Press **⌘O** to switch folders in just the active window. Windows on the same folder share favorites and icons. When you save a note, other windows showing it reload the saved text. If you have unsaved edits in another window, Zirconia keeps them and shows **Disk changed**. Press **⌘S** there to review the conflict or save a separate copy.

Use the **Window** menu to switch windows. **⌘W** closes the active window. Closing the last window quits Zirconia.

## Editing

Use **Live** to read a note and reveal Markdown on the current line. Click a link to follow it or hold Option while clicking to edit the source. **Raw** shows the entire file with syntax colors. Switching modes never converts the file. Open Markdown and MDX files with the same editor. MDX components remain source text and never execute.

Use your mouse’s Back and Forward buttons, the toolbar arrows, or the **Go** menu to revisit files. Zirconia restores your selection when you return to a note. Opening another file after going back clears the forward history. Switching folders starts a new history.

| Action | Shortcut |
| --- | --- |
| New note / folder | ⌘N / ⇧⌘N |
| New window / close window | ⌥⌘N / ⌘W |
| Open folder / file | ⌘O / ⇧⌘O |
| Quick Open | ⌘P |
| Search vault / current file | ⇧⌘F / ⌘F |
| Next / previous match | ⌘G / ⇧⌘G |
| Switch Live / Raw | ⇧⌘E |
| Insert link / embed | ⌘K / ⇧⌘K |
| Copy link to selection | ⌥⌘C |
| Follow link at cursor | ⌘Return |
| Navigate back / forward | ⌘[ / ⌘] |
| Toggle the current section | ⌥⌘← |
| Fold / unfold all | ⇧⌥⌘← / ⇧⌥⌘→ |
| Toggle sidebar / inspector | ⌥⌘S / ⌥⌘I |
| Toggle formatting bar | ⇧⌘T |
| Bold / italic / inline code | ⌘B / ⌘I / ⌘E |
| Strikethrough / highlight | ⇧⌘X / ⇧⌘H |
| Heading levels 1–6 | ⌘1 through ⌘6 |
| Task list / table | ⇧⌘L / ⌥⌘T |
| Save / save a copy | ⌘S / ⇧⌘S |
| Undo / redo | ⌘Z / ⇧⌘Z |

Write `H~2~O` for a subscript and `x^2^` for a superscript. The default highlight is `==yellow text==`. Specify a color using `==blue:words==`. Yellow, blue, green, orange, pink, purple, and six-digit hex colors such as `==#A3CEFF:words==` work.

Right-click an item in the sidebar to change its icon to an emoji or an SF Symbol. SVG, OBJ, STL and RTF files have a **Preview** and **Source** switch. Binary files stay in the preview when you try to edit them. The same **⇧⌘E** shortcut works in these files.

## Properties and search

Use the **Properties** section of the inspector to add or edit a top-level YAML key. Enter a single line of YAML as its value. Click a multiline property to reveal the original front matter and edit it in place. Right-click a property to find related notes. Command-click an inline hashtag to search that tag.

Press **⇧⌘F** and try the following queries. Property names, values and tags are case insensitive. An ordinary text search matches word prefixes. Quick Open searches filenames and paths.

| Query | Finds |
| --- | --- |
| `optics prism` | Text with both word prefixes |
| `#optics` or `tag:optics` | The inline hashtag or a matching item in `tags` or `tag` front matter |
| `property:status` | Notes with a top-level status property |
| `property:status=In progress` | Notes with that exact property value |

Search reads the local index. New files appear as the background scan progresses. Use **Refresh Index** in the folder menu if a storage provider has delayed its change notifications.

## Links that travel with your files

Start typing `[[` or press **⌘K** to search. Select a file with Return. Use **⌘Return** to enter a custom target. The picker also accepts HTTP and HTTPS addresses. A leading slash in a wiki link anchors it at the vault root. Ordinary paths resolve relative to the referring note, then at the root. A bare name also searches the index for the shortest matching path. Use explicit paths when names repeat.

| Destination | Markdown |
| --- | --- |
| File and display text | `[[/Research/Refraction.md\|Refraction]]` |
| Heading | `[[The color of light#At the workbench]]` |
| Heading that looks like a cell address | `[[Experiment#heading=CO2]]` |
| Heading in the same file | `[[#Observations]]` |
| Block with a trailing `^setup` ID | `[[Experiment#^setup]]` |
| Sentence or selection | `[[Experiment#text=White%20light]]` |
| Source line | `[[Experiment#L12]]` |
| Table row, column, or cell | `[[Notes#row=3]]`, `[[Notes#col=B]]`, `[[Notes#C3]]` |
| Cell in the second table | `[[Notes#table=2&cell=B3]]` |
| Timestamp | `[[Recording.m4a#t=1:15]]`, `[[Film.mov#t=42]]` |
| PDF page | `[[Report.pdf#page=4]]` |

Choose **Copy Block Link** in the editor’s context menu to add an ID and copy a link. A link to selected text finds the first matching string in the destination. Blocks are preferable when a sentence can move or appear more than once. Table coordinates are positional and can change after sorting. Moving or renaming a file keeps the existing link text in other notes.

## Embeds and callouts

Put an embed on its own line. Use a corner handle to resize it. The hover controls open it separately, edit the source, or set dimensions and clip times. A web embed loads only after you click **Load Website**.

Drag in a file or paste a screenshot with **⌘V**. Zirconia saves pasted images and external files in the vault’s **Attachments** folder. Files already in the vault are linked in place. Undo removes the inserted Markdown and leaves the attachment available for other notes.

```markdown
![[/Attachments/Dispersion.svg|640]]
![[Preview.mp4#t=10,22|640x360]]
![[Conversation.m4a#t=31,47|480]]
![[/Attachments/Prism.obj|540x280]]
![[Report.pdf#page=4|620x500]]
![[https://example.com|600x360]]
![Alt text|560](images/photo.webp)
```

Drag an OBJ or STL model to rotate. Pinch or Option-scroll to zoom. Double-click to reset the camera. Playback bounds are local to the embed and leave the underlying audio or video unchanged.

```markdown
> [!tip|lightbulb.fill|#5653C9] Keep the angle fixed
> Measure **both** angles from the same normal.
```

The optional fields after the type specify an SF Symbol or emoji, then a color. Basic callouts such as `> [!warning] Title` have built-in colors and icons.

## Tables

Click a cell to see its source in the formula field. Double-click or start typing to edit. Press Return to calculate. Select a cell and press **⌘V** to paste a rectangular block of tab-separated data, including spreadsheet formulas. The table expands to fit. **⌘C** copies calculated values for the selected cell, row or column. Choose **Copy Table Values** in the table menu to include all data and headings. The first data row is row 1. The header row holds names only. Column headers open a menu for sorting, filling down, conditional formatting, and copying links. Use the plus controls under a table to add rows or columns.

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
