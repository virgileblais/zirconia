# Zirconia 2.0.0 performance checks

Both tests use optimized arm64 builds on an Apple silicon Mac running macOS 27.2.1. They create 100,000 local Markdown files and a fresh SQLite index. The OS may still have the newly written files in cache. All timings exclude generating and deleting the test data.

## Working in the app

Run `make stress` in a graphical session. [The native test](../app/PerformanceChecks.swift) puts 25,000 files and 300 folders at the root. It opens a 500-paragraph note with links, bold text and highlights while the first scan is running. It inserts 30 characters, checks that all of them survived, finds the last numbered note, then switches between distant root rows and newly expanded folders. See `build/release/verification/performance.txt` for the latest run.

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

During each file read the test checks that the previous editor contents and line and column display remain visible. When the file arrives it checks its text, editability, position display and sidebar selection. The switch times include loading and layout in an offscreen AppKit window. Physical screen refresh and input-device latency are outside this measurement. Synchronous input times cover the TextKit insertion call. Some parsing and automatic writes complete asynchronously.

The final preview searches `**/*.md` for `\bzircon(99999)\b` and substitutes `sample$1`. Its elapsed time includes a repeat scan, candidate filtering, reading the match and constructing the edit. The test checks both the capture expansion and the original file on disk.

## Index and search

Run `make bench`. [The Rust benchmark](../examples/benchmark.rs) generates a separate folder of 100,000 notes across 400 subfolders. Each note includes a status, two tags, a unique term, two links and a task list.

| Operation | Time |
| --- | ---: |
| Build the index from scratch, zero errors | 7.29 s |
| Rescan the unchanged folder, zero files reindexed | 143.92 ms |
| Write and refresh one note | 0.91 ms |

The main SQLite file occupied 121 MiB. The benchmark runs each query 11 times, requesting at most 60 results. Each time includes fetching the results.

| Query | Returned | Median | Slowest |
| --- | ---: | ---: | ---: |
| `specimen99999` | 1 | 5.91 ms | 6.79 ms |
| `Observation 3050` | 13 | 9.65 ms | 9.84 ms |
| `atmospheric scattering` | 60 | 14.56 ms | 14.69 ms |
| `"atmospheric scattering"` | 60 | 0.35 ms | 0.51 ms |
| `scattering AND NOT aurora` | 60 | 1.53 ms | 1.55 ms |
| `after:01-01-2020 AND (scattering OR quartz)` | 60 | 1.83 ms | 2.00 ms |
| `before:01-01-2000` | 0 | 0.44 ms | 0.46 ms |
| `tag:series12` | 60 | 0.25 ms | 0.32 ms |
| `property:status=Draft` | 60 | 0.17 ms | 0.19 ms |
| `no such word` | 0 | 6.95 ms | 7.66 ms |

## Scope

These results describe short synthetic notes on local storage. CPU load, filesystem caches, directory layout, size and content all affect latency. Run both tests on your target Mac to check variability. Live synchronization, network volumes, remote downloads and comparisons against other apps are outside these tests.
