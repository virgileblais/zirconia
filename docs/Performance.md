# Zirconia performance checks

The Mac benchmarks use optimized arm64 builds on an Apple silicon Mac running macOS 27.2.1. They create 100,000 local Markdown files and a fresh SQLite index. The OS may still have the newly written files in cache. All timings exclude generating and deleting the test data.

## iOS Simulator with 100,000 local files

Run `make bench-ios` to create a disposable notebook inside the simulator. The [scale test](../tests/Shared/ScaleTests.swift) writes 1,000 short Markdown files in each of 100 subfolders and uses the same security scope, file coordination, Rust engine and SQLite index as the iOS app. It verifies the file count, search results and saved text, then deletes the test notebook and index.

A Release run on the arm64 iPhone 17 simulator with iOS 27.0, Xcode 27.3 and macOS 27.2.1 produced the following timings. Creating the test files took 11.19 seconds before the initial scan. The files may still have been in the host's disk cache.

| Operation | Result |
| --- | ---: |
| Build the initial index, zero deferred or failed files | 4.57 s |
| Rescan without changes | 148 ms |
| Expand a folder and reveal a specific note | 5.64 ms |
| Search for a unique term inside a note, 60 queries | 0.49 ms median, 0.66 ms p95 |
| Read, decode and parse a short note, 60 opens | 1.10 ms median, 1.25 ms p95 |
| Save and refresh a single file | 3.93 ms |

These measurements cover local file access and processing. They exclude UI drawing, search debounce, software keyboard latency, physical device storage and provider downloads. The [sidebar tests](../tests/Shared/FolderTreeTests.swift) separately exercise paging and jumping to a distant row in a single directory of 100,000 in-memory entries.

### Large folder navigation

A separate iPhone simulator check put all 100,000 Markdown files in one folder and started the app with a fresh index. Quick Open found a unique phrase in the last file alphabetically. **Show in Files** brought that file into view. It stayed visible after **Refresh Index**, and a text edit survived relaunch. The check also verified the saved bytes and file count on disk.

For a faster regression check, `testFilePageAfterRefresh` in the [UI suite](../tests/iOSUI/NotebookTests.swift) uses 321 extra files to exercise the same page boundary. The timing table above uses the 100-subfolder layout.

## Inline link lookup in 4.0.0

The [benchmark](../crates/zirconia-engine/examples/benchmark.rs) requests six filename matches, enough for five suggestions when the current note is among the hits. Each query ran 11 times on a freshly indexed 100,000-note folder. The table shows median database time in milliseconds. It excludes the 25 ms typing delay and AppKit drawing.

| Query | Before prefix lookup | With prefix lookup |
| --- | ---: | ---: |
| Recently changed files | 0.14 | 0.13 |
| `ob` | 13.71 | 0.17 |
| `Observation 3050` | 6.18 | 0.16 |
| `vation 1234` | 6.38 | 6.63 |

The index now seeks directly to names that start with the query. When there are too few prefix matches, Zirconia also searches inside names and paths. The second run indexed all files in 8.19 s with zero errors and scanned the unchanged folder in 146 ms with zero files reindexed. These are local, synthetic measurements. File sizes, cloud downloads and disk caches affect timings.

## Index and search in 3.0.0

Run `make bench` in a terminal. [The Rust benchmark](../crates/zirconia-engine/examples/benchmark.rs) creates 400 subfolders and 100,000 notes. Each note includes a status, two tags, a unique term, two links and a task list.

Both runs used the same release executable. The first ran at its inherited priority because macOS declined the priority change. The second ran with `nice -n 10 make bench` at lower priority. These are individual samples. Cache state and competing work can affect them.

| Operation | Inherited priority | Lower priority |
| --- | ---: | ---: |
| Open the root and list its 400 folders | 10.30 ms | 6.24 ms |
| Build the index from scratch, zero errors | 8.17 s | 8.53 s |
| Rescan the unchanged folder, zero files reindexed | 156.46 ms | 177.03 ms |
| Write and refresh one note | 13.90 ms | 1.77 ms |
| Main SQLite file size | 120 MiB | 121 MiB |

Each query ran 11 times per folder, with a limit of 60 results. Both runs returned the same number of matches. Times show the median and slowest query in milliseconds, including fetching the results.

| Query | Returned | Inherited priority, median / slowest | Lower priority, median / slowest |
| --- | ---: | ---: | ---: |
| `specimen99999` | 1 | 6.37 / 7.16 | 6.59 / 7.06 |
| `Observation 3050` | 13 | 10.43 / 10.73 | 10.73 / 11.87 |
| `atmospheric scattering` | 60 | 15.36 / 15.81 | 15.74 / 16.97 |
| `"atmospheric scattering"` | 60 | 0.37 / 0.50 | 0.40 / 0.60 |
| `scattering AND NOT aurora` | 60 | 1.61 / 1.71 | 1.91 / 1.95 |
| `after:01-01-2020 AND (scattering OR quartz)` | 60 | 2.01 / 2.20 | 1.61 / 1.96 |
| `before:01-01-2000` | 0 | 0.45 / 0.51 | 0.10 / 0.13 |
| `tag:series12` | 60 | 0.27 / 0.34 | 0.23 / 0.33 |
| `property:status=Draft` | 60 | 0.18 / 0.20 | 0.14 / 0.17 |
| `no such word` | 0 | 7.65 / 8.29 | 7.93 / 8.79 |

## Working in the app, historical 2.0.0 results

These two measurements predate the 3.0.0 interface changes. The graphical benchmark has not been rerun for 3.0.0.

Run `make stress` in a graphical session. [The native test](../apps/macOS/PerformanceChecks.swift) puts 25,000 files and 300 folders at the root. It opens a 500-paragraph note with links, bold text and highlights while the first scan is running. It inserts 30 characters, checks that all of them survived, finds the last numbered note, then switches between distant root rows and newly expanded folders. See `build/release/verification/performance.txt` for the latest run.

| Measurement | Run 1 | Run 2 |
| --- | ---: | ---: |
| Open the formatted note | 40.79 ms | 39.64 ms |
| Populate the tree with 25,300 root items | 94.08 ms | 93.45 ms |
| Initial index, zero unreadable files | 4.26 s | 4.35 s |
| Text input, median / maximum | 0.54 / 3.44 ms | 0.54 / 3.48 ms |
| Main-loop timer at 16 ms, p95 / maximum | 17.80 / 48.64 ms | 17.59 / 50.38 ms |
| Find the last numbered note | 4.97 ms | 4.90 ms |
| Switch notes, median / p95 / maximum | 9.29 / 17.68 / 18.59 ms | 9.54 / 17.03 / 19.54 ms |
| Note and sidebar both ready, median / p95 / maximum | 10.34 / 34.85 / 35.50 ms | 17.03 / 35.47 / 39.68 ms |
| Folder regex preview | 276.54 ms | 279.14 ms |

In the current test, each file read must leave the previous editor contents and selection intact. When the file arrives the test checks the text, editability and sidebar selection. The switch times include loading and layout in an offscreen AppKit window. Physical screen refresh and input-device latency are outside this measurement. Synchronous input times cover the TextKit insertion call. Some parsing and automatic writes complete asynchronously.

The final preview searches `**/*.md` for `\bzircon(99999)\b` and substitutes `sample$1`. Its elapsed time includes a repeat scan, candidate filtering, reading the match and constructing the edit. The test checks both the capture expansion and the original file on disk.

## Scope

These results describe short synthetic notes on local storage. CPU load, filesystem caches, directory layout, size and content all affect latency. Run both tests on your target Mac to check variability. Live synchronization, network volumes, remote downloads and comparisons against other apps are outside these tests.
