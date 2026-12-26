# Zirconia 4.3.0

Zirconia is a native editor for Mac, iPhone and iPad. Open folders of Markdown, code, documents, recordings and 3D models. Write directly in your files, open several notes in tabs, and follow links into individual paragraphs, table cells or moments in a recording.

On iPhone and iPad, tap a line to reveal its Markdown. Swipe the Liquid Glass formatting bar above the keyboard to reach more tools. The [iOS guide](docs/iOS.md) covers opening folders in Files, touch gestures, hardware keyboards and iPad windows.

The Mac window uses an AppKit toolbar and a resizable, floating Liquid Glass sidebar. The logo stays visible when the sidebar closes. Click a parent folder in the breadcrumb trail to reveal it in the file tree.

Open **View → Customize Toolbar…** and drag buttons, dividers or spacers from the panel to the formatting bar. Drag items along the bar to reorder them or drag them off to remove them. Right-click a file or folder and choose **Change Icon… → Choose Image…** to give it an SVG, PNG or another image supported by macOS.

## New in 4.3.0

- Drag a selection from **Files** into another app to share it. To open a folder during a move, pause over it until it blinks.
- Right-click a file or folder and choose **Duplicate** to make a copy beside it.
- **Quick Open** and sidebar **Search** now find folders, including empty ones. Right-click a result to reveal it in Finder or the file tree, copy its path or open its folder in Terminal.
- In **Live**, hover just left of a heading and click the caret to collapse or expand its section.
- Double-click a name or value in **Properties** to edit front matter in Live. Double-click a file or folder name in the sidebar to rename it. Renaming a new untitled note also gives it a heading.
- Underline text with **⌘U**. Select several list items to apply or remove a style in one step. Bullets and checkboxes stay clear of strikethrough.
- Drag a table border to resize a row or column. Double-click a border to fit its contents.
- To silence invalid actions, turn off **Play a sound for invalid actions** in **Zirconia → Settings…**.
- Live uses the full text width for horizontal rules and keeps rendering the sections between them. Scrolling and editing Mermaid source keep the surrounding text steady.

## New in 4.2.1

- **Live** displays YAML front matter in a separate Liquid Glass **Properties** panel on the right. Select values to copy them or scroll through long lists independently of the note.
- **Quick Open** (⌘P) searches inside documents. Filename and path matches appear first, followed by matching excerpts. Select a content result to jump to the match.
- The sidebar field now reads **Search**. Press **⇧⌘F** to focus it.

## Fixes in 4.2.0

- Press Escape or click outside a selected range to clear it. Clicks in the margins beside files no longer select or open them.
- **Search Folder** shows matches as the index fills and handles common prefixes in large files faster. **Quick Open** can find files while a folder search is running.

## New in 4.1

- Right-click Zirconia in the Dock to open a **New Window** or create a **New Note**.
- Click a row in **Files**, then Shift-click another row to select the range. Drag, copy, cut or move the selection to the Trash.
- Press **⌘Z** to undo creation of a note or empty folder and **⇧⌘Z** to redo it.
- Items go directly to the Trash by default. To ask first, open **Zirconia → Settings…** and enable **Ask before moving items to the Trash**.

## New in 4.0

- Type `[[` to see filenames at the caret and press Tab to complete a link. Bare domains open over HTTPS when no local note matches.
- Type `12*8=` and press Tab to accept **96**. Define variables anywhere in the note and change an input to update dependent results.
- Use **Font** and **Text Color** on the toolbar. Right-click the highlighter for its color palette. Click a Mermaid diagram to edit its source in place.
- Double-click a table cell to edit a formula. Name rows and columns, drag a range to move it, and copy or cut selections with their headers. Tab at the right edge adds a column.
- Images and videos fit their previews. Zoom an image or a 3D model with **⌘+** and **⌘−**. Use the ViewCube and Home to orient a model. Click the folder collapse button again to restore the previous tree.

## Start writing on Mac

1. Open **Zirconia.app**. Choose **Open Folder** (⌘O) for a local, iCloud Drive or Dropbox folder, or **Open File** (⇧⌘O) for a single document.
2. Press **⌘N** and type a title directly in the new note’s first heading. Zirconia creates **untitled-1.md** or the next available name immediately. Typing **Foo Bar** names it **foo-bar.md**.
3. Move the cursor onto a line in **Live** to see its Markdown. **⇧⌘E** toggles **Raw**. Select a word and type `**` to make it bold. Click the highlighter for yellow or right-click to choose a color.
4. Use **⌘P** to open a file, **⌘T** for a tab and **⌥⌘N** for a window. Command-click or middle-click a file to open it in another tab.
5. Press **⇧⌘F** to search the folder. Try `"red glass" AND #optics NOT draft`. Use **⌥⌘F** to replace text in the current file or **⇧⌥⌘F** to review replacements across files.

Changes write automatically. The [writing guide](docs/Notes.md) covers naming, keyboard shortcuts, file filters, Mermaid, tables, media and links.

## Install or update on macOS

Quit Zirconia. Open `Zirconia-4.3.0.dmg` and drag **Zirconia** onto **Applications**. Choose **Replace** if Finder asks, then eject the disk image and open Zirconia from Applications.

## Build for iPhone and iPad

Use the [build prerequisites](#build-on-macos) with an iOS 26 or newer SDK and simulator. Run `make workspace`, open `Zirconia.xcworkspace`, select **ZirconiaIOS** and run on an iPhone or iPad simulator. A physical device requires a development team and signing. See [build and test](docs/iOS.md#build-and-test) for simulator selection and terminal commands.

## Repository layout

[Tuist](https://tuist.dev/en/docs/guides/features/projects) generates the Xcode workspace from [Project.swift](Project.swift) and [Workspace.swift](Workspace.swift). Edit the manifests and run `make workspace` again after adding, moving or removing files. The workspace, Xcode project and compiled libraries stay out of Git.

| Directory | Responsibility |
| --- | --- |
| [apps/macOS](apps/macOS) | AppKit, TextKit views, window management, FSEvents and native previewers |
| [apps/iOS](apps/iOS) | SwiftUI scenes, UIKit editor, Files access, mobile previews and starter notes |
| [apps/Shared](apps/Shared) | Text styling, adaptive colors, Mermaid rendering and Metal model view |
| [packages/ZirconiaShared](packages/ZirconiaShared) | UTF-16 text utilities and navigation history |
| [packages/ZirconiaCore](packages/ZirconiaCore) | Swift interface to Rust, vault operations, queries and model geometry |
| [packages/ZirconiaEditor](packages/ZirconiaEditor) | Document preparation, Live projections, properties, links, table navigation and formatting |
| [packages/ZirconiaStorage](packages/ZirconiaStorage) | Coordinated saves, encoding, conflicts, attachments and folder edits |
| [crates/zirconia-engine](crates/zirconia-engine) | Cargo library, C interface, integration tests and benchmarks |
| [tests](tests) | Shared Swift tests, iOS keyboard and UI tests, Mac checks and the sample notebook |

The four Swift libraries use Swift package access within the Zirconia workspace. They stay independent of AppKit and UIKit. Only ZirconiaCore imports the engine's C module. Tuist tracks the Cargo manifests, Rust source, toolchain and headers as inputs to [the engine build](scripts/engine.sh). Xcode links the optimized static XCFramework in both configurations. It contains separate libraries for macOS, iOS devices and iOS Simulator. The terminal checks can still use a debug Rust build.

## Build on macOS

Use a Metal-capable Mac running macOS 26 or later and Xcode with the macOS and iOS 26 or newer SDKs. Select Xcode as the active developer directory. Search uses the system SQLite with FTS5.

The repository pins the Rust toolchain, Cargo dependencies and Tuist CLI. On the first build, [the Cargo launcher](scripts/cargo.sh) uses [rustup](https://rustup.rs/) to install the compiler and target libraries from [rust-toolchain.toml](rust-toolchain.toml). If rustup is missing, the launcher verifies a pinned installer and keeps its toolchain under `~/Library/Caches/Zirconia/DeveloperTools`. It leaves your shell configuration and system compiler unchanged. Workspace generation downloads Tuist into `build/tuist` and checks its SHA-256 checksum. The first build requires network access.

```sh
make workspace
open Zirconia.xcworkspace
```

Select the **ZirconiaMac** scheme to run the editor or **SharedTests** to run the shared suite. To build the installer directly from the terminal, run `make package`.

The first packaging run uses Xcode’s Python to download the hash-pinned installer tools into `build/dmg-tools`. They run only during packaging. The build creates `Zirconia-4.3.0.dmg` and `Zirconia-4.3.0.zip` under `build/release`, each with a `.sha256` checksum and an unversioned copy. It mounts the DMG read-only without opening Finder and checks the app, signature, Applications shortcut and icon layout.

The app is built for the host architecture and uses an ad hoc signature. Distribution to other Macs may require Developer ID signing and notarization.

The 4.3.0 build targets Apple silicon. The build host uses macOS 27.2.1, Xcode 27.3 and the official Rust 1.99.1 compiler and standard library. Use a Rust distribution whose standard library supports the macOS 26 deployment target. The build host's Homebrew Rust package targets macOS 27. Running on macOS 26 remains unverified.

| Command | What it does |
| --- | --- |
| `make workspace` | Generates the Tuist workspace and prepares the Rust dependency |
| `make xcode-mac` | Builds the Mac scheme in the generated workspace |
| `make test-shared` | Runs the cross-module Swift Testing suite on Mac |
| `make ios` / `make ios-device` | Builds for Simulator or compiles the unsigned Release device app |
| `make test-shared-ios` / `make test-ios` | Runs shared tests or the app’s keyboard and UI tests on the chosen simulator |
| `make bench-ios` | Exercises the Release engine with 100,000 temporary files in the simulator |
| `make debug` | Builds under `build/debug` |
| `make check` | Checks formatting, Clippy diagnostics and Swift types |
| `make test-headless` | Runs Rust and Swift core tests without opening the app or requesting input focus |
| `make test-sidebar` | Checks the file tree, sidebar search, Quick Open results and Live properties in memory without showing a window |
| `make test-views` | Checks AppKit controls, private clipboards and TextKit in memory without activating windows |
| `make test-previews` | Tests offline WebKit rendering, SVG zoom and Metal model controls in a background process. With ffmpeg installed, also tests portrait and landscape video |
| `make test` | Runs the core and view checks, then a native debug session |
| `make verify` | Exercises the optimized app and writes component snapshots to `build/release/verification` |
| `make screenshots` | Captures the system-rendered test window and its sheets in `build/debug/verification` |
| `make bench` | Measures indexing, a repeat scan, searches and a single-file refresh |
| `make stress` | Opens, edits, switches and searches notes in a 100,000-file folder |

The [performance report](docs/Performance.md) explains the workloads and results. The `test`, `verify`, `screenshots` and `stress` targets open app windows and can take keyboard focus. Use `test-headless`, `test-views` and `bench` for terminal-only checks. Optional `ffmpeg` and `cwebp` executables generate codec test files. The test notebook lives under `tests/` and stays out of the app bundle.

The debug screenshot runner uses ScreenCaptureKit to capture only the current process’s sample window and its sheets. It exercises light and dark appearances, narrow layouts, search, and media controls. The release build excludes that runner.

## Files and privacy

- Files stay in place. Your provider manages sync, recovery and version history. Coordinated atomic writes check the last known bytes before replacing a document. A conflicting edit requires a choice to keep editing, reload or replace the disk version.
- On Mac, opening a file outside the current folder opens its parent folder. On iOS, a single-file grant stays limited to that file. Importing an external attachment copies it into `Attachments`. If you switch notes during import, completed files remain there for later insertion.
- A disposable SQLite index stores paths and local text in `~/Library/Caches/Zirconia/Index` on Mac and in the app's Caches directory on iOS. Icons, favorites, layout and the last folder stay in device preferences. Tabs and windows for one folder share a single index and file watcher.
- The index skips dotfiles, symbolic links, `node_modules` and `__pycache__`. Cloud-only files marked as dataless by the operating system are indexed by name. A provider can download content when you open a file.
- Embedded websites require a click and load in a nonpersistent WebKit session. Mermaid renders locally using a bundled [Mermaid runtime](https://mermaid.js.org/config/usage.html) and [license notices](Resources/Licenses/Mermaid.txt). The maintenance script `scripts/vendor-mermaid.sh` refreshes the pinned dependency. Normal builds and diagram rendering never invoke npm. MDX components remain plain source.

## Implementation and limits

Rust parses Markdown, evaluates table formulas and note calculations, reads meshes, matches text and maintains the incremental SQLite index. Swift hosts AppKit windows on Mac, SwiftUI scenes and UIKit views on iOS, and Liquid Glass controls and TextKit on both. UTF-16 mappings keep displayed text, hidden delimiters, folds and native widgets aligned with the source. Previewers use ImageIO, PDFKit, Quick Look, AVFoundation, WebKit and MetalKit.

- Above 1 MiB, text stays editable in Raw mode with visible-range coloring. The index reads up to 4 MiB per file and the sidebar shows up to 150 results. Folder replacement checks eligible local files up to 16 MiB each. It stages up to 500 candidate files per page with a 64 MiB target for the text and original bytes.
- Text editing supports UTF-8 and byte-order-marked UTF-16 and UTF-32. Available document renderers and media codecs depend on the operating system.
- Math uses one expression per line in Markdown and MDX notes up to 1 MiB. Tab-accepted answers carry a `<!--calc-->` marker in Raw. Expressions are limited to 4 KiB per line and evaluated without executing code.
- Live tables support numeric formulas within one Markdown table, up to 256 columns and 200,000 cells including headers. Larger tables remain editable as source.
- The Metal viewer opens OBJ and STL geometry with a built-in material, up to 256 MiB and two million triangles. Other formats use available system previews.
- Renames and moves update navigation, icons and favorites. Link text in other notes is left untouched. Review path-based links after renaming or moving their targets.
