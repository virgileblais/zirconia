# Zirconia

A native Mac notebook for a folder of Markdown, code, documents, recordings and models. Open a folder in place, write in live Markdown, and follow links into individual paragraphs, table cells or moments in a recording.

![The editable Fieldbook with its file tree, live Markdown, outline, properties and backlinks](docs/Zirconia.png)

## Start writing

Open `build/release/Zirconia.app`. The first launch creates a writable **Fieldbook** with sample notes, a vector illustration and a small OBJ model. Choose **Using Zirconia** in Favorites for an introduction.

- **⌘O** opens a folder, including one in iCloud Drive or Dropbox. **⌘N** creates a note.
- **File → New Window** (**⌥⌘N**) opens the current file in a second window. To put a different file beside it, right-click that file in the sidebar and choose **Open in New Window**.
- **⌘P** finds a file by name. **⇧⌘F** searches the vault. **⌘F** searches the open source.
- Use the mouse’s **Back** and **Forward** buttons or **⌘[** and **⌘]** to revisit files.
- **⇧⌘E** switches between Live and Raw. In Live, the line under your cursor shows its Markdown.
- **⌘K** inserts a link. **⇧⌘K** embeds a file. Drop a file from Finder or paste a screenshot with **⌘V**.
- **⌥⌘←** folds the current section. **⇧⌥⌘←** folds all sections. **⇧⌥⌘→** expands them.

The [writing guide](docs/Notes.md) covers syntax, keyboard shortcuts, metadata, media clips, spreadsheet formulas, formatting rules and deep links.

## Build on macOS

Use a Metal-capable Mac, macOS 26 or later, Xcode with the macOS 26 or newer SDK, and Rust 1.88 or newer with Cargo. Select Xcode as the active developer directory. The first build fetches the dependencies pinned in `Cargo.lock`. The app uses the system SQLite with FTS5.

```sh
make
make run
```

The default build targets the host architecture. The included build was tested on Apple silicon with macOS 27.2.1, Xcode 27.3 and Rust 1.99.1. The project targets macOS 26 for Liquid Glass. The Homebrew Rust standard library on the build Mac contains some objects built for macOS 27, so compatibility with macOS 26 still needs testing. The build is signed locally with an ad hoc identity. Distributing it on other Macs may require a Developer ID signature and notarization.

| Command | Result |
| --- | --- |
| `make debug` | Build a debug app under `build/debug` |
| `make check` | Check Rust formatting, Clippy diagnostics and Swift types |
| `make test` | Run Rust tests, Swift core checks and a native debug session |
| `make verify` | Exercise the release app and save native view captures in `build/release/verification` |
| `make bench` | Measure indexing, a repeat scan, searching and a changed file in Rust |
| `make stress` | Open, type and search in the app while indexing 100,000 synthetic notes |
| `make package` | Verify the signature and write `build/release/Zirconia.zip` |

The [performance report](docs/Performance.md) describes two synthetic 100,000-note workloads, including inputs, timings and variability.

The native checks require a logged-in graphical session. Optional `ffmpeg` and `cwebp` executables generate codec test files. Zirconia itself does not invoke them. Test vaults live in a temporary directory and are removed on normal test completion.

## Files and privacy

Zirconia edits files in place. Your storage provider handles sync, recovery and version history. Autosave uses coordinated atomic writes and checks the previous bytes before replacement. If another window or application changes a file while you have unsaved edits, use **⌘S** to review the conflict. You can save a separate copy, cancel, reload the disk version or deliberately replace it.

- The sample vault lives in `~/Library/Application Support/Zirconia/Fieldbook`.
- The disposable search index under `~/Library/Caches/Zirconia/Index` includes local text and file paths. Icons, favorites, layout and recently opened locations are local Mac preferences.
- Opening an external file makes its parent directory the active vault if the file is outside the current vault. Importing an external attachment copies it in the background into the vault’s `Attachments` folder. If you switch notes during an import, completed files stay in that folder for insertion later.
- The index skips dotfiles, symbolic links, `node_modules` and `__pycache__`. Files reported as cloud-only by macOS are cataloged by name. A provider may download content when you explicitly open a file.
- Websites require a click to load in a nonpersistent WebKit session. MDX components remain source text. The app uses no accounts, telemetry or community plug-ins.

## Implementation

Rust parses Markdown with source offsets, calculates pipe tables, parses meshes, and maintains an incremental SQLite search and backlink index. Independent readers, bounded worker queues and batched writes keep search available during a scan. The sidebar requests directories as they expand. Files are opened directly from disk.

Swift implements the AppKit windows, Liquid Glass controls and TextKit editor. Windows showing the same folder share one index and file watcher. A projection maps displayed text to UTF-16 source ranges, so hidden punctuation, embedded controls and folds never enter the saved Markdown. Native previews use ImageIO, PDFKit, Quick Look, AVFoundation, WebKit and MetalKit. The Metal model viewer draws triangles on demand and supports rotation, zoom and wireframe.

## Scope

- Markdown and MDX files over 1 MiB open in editable source mode. The search index reads up to the first 4 MiB of each eligible text file. Search results are capped at 150 per query.
- Text editing supports UTF-8 and byte-order-marked UTF-16 and UTF-32. Other files can use system previews. Available document renderers and media codecs vary by Mac.
- Interactive tables support numeric formulas within a single Markdown table. The grid supports up to 256 columns and 200,000 cells including headers. Larger tables remain editable as source.
- OBJ and STL previews render geometry with a built-in material. The mesh reader accepts up to 256 MiB and two million triangles. Other formats use available macOS previews.
- Moving or renaming an item leaves link text in other notes unchanged. The [writing guide](docs/Notes.md) explains how to choose unambiguous destinations.
