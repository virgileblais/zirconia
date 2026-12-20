# Performance checks

These measurements were taken on an Apple silicon Mac running macOS 27.2.1 with optimized builds. The folders and the SQLite indexes were created from scratch on local storage. The note files had just been generated, so their contents could have been in the system file cache. The tests exclude generation and cleanup time.

## Open and type during a scan, then search

Run `make stress`. The app creates a temporary vault of 100,000 short notes. The root contains 25,000 files and 300 folders. While indexing, the app displays the root in an AppKit outline, opens a 500-paragraph note with links, bold text and highlights, then sends 30 consecutive insertions to the native editor. It checks the resulting text and searches for the last numbered note. The report appears in `build/release/verification/performance.txt`.

| Measurement | Earlier build 1 | Earlier build 2 | Packaged release |
| --- | ---: | ---: | ---: |
| Open and populate the formatted note | 44.45 ms | 42.27 ms | 170.24 ms |
| Populate the root outline with 25,300 items | 87.84 ms | 88.25 ms | 290.02 ms |
| Finish the initial index | 4.05 s | 4.23 s | 10.50 s |
| Unreadable files | 0 | 0 | 0 |
| Synchronous text input, median / maximum | 0.68 / 4.39 ms | 0.70 / 4.47 ms | 1.30 / 11.20 ms |
| Main-loop timer interval, p95 / maximum | 17.59 / 45.21 ms | 17.63 / 43.52 ms | 17.79 / 135.11 ms |
| Find the last numbered note | 5.03 ms | 5.09 ms | 11.19 ms |

All three runs verified that the editor kept all 30 insertions and returned the expected note for a unique search after indexing. The input measurement times the call to TextKit. Parsing, display refresh and autosave can complete later. A timer scheduled at 16 ms samples main-thread delays. The outline and note measurements time data and layout readiness in an offscreen window. They do not measure physical display latency.

The packaged build took longer on this run. Its two timer intervals above 60 ms occurred within the first 300 ms, while the window was opening and the outline was filling. These observations do not establish a cause for the timing difference.

## Repeat scans and metadata

Run `make bench`. The Rust benchmark generates a separate set of 100,000 short notes in 400 folders. Every note includes a status, two tags, two links and a task list. The same run scans the folder again, performs queries 11 times each with a 60-result limit and changes one file.

| Measurement | Observed run |
| --- | ---: |
| Initial index | 23.24 s |
| Unchanged scan | 317 ms, zero notes reindexed |
| Refresh a single edited note | 1.71 ms |
| Unique term, median | 14.60 ms |
| Common two-word query, median | 28.91 ms |
| Tag filter, median | 0.44 ms |
| Exact property filter, median | 0.26 ms |
| Main SQLite database | 115 MiB |

## Interpreting the numbers

The two workloads use different content and directory structures. Timing depends on CPU and disk contention, file sizes and provider behavior. Earlier development runs of the app workload took between 3.73 and 19.17 seconds after parallel indexing was introduced. One of those runs recorded a 632 ms main-thread gap. The numbers above describe specific runs and have no fixed performance guarantee.

No third-party application was benchmarked. Test your own workload on a representative copy if you need a direct comparison. Live Dropbox or iCloud synchronization, network volumes and remote placeholder downloads were outside these tests.
