# MiniCC EA core workload

Run from a checkout containing the comparison commits. The harness reads each ref with `git show` and uses temporary fixture directories. No checkout, network or app data is required.

```sh
python3 Tests/CorePerformance/run.py aeb9d2c HEAD
python3 Tests/CorePerformance/run.py 573c7ee 52880ce
```

Use `WORKTREE` for an uncommitted candidate. Requires Python 3, Swift 5 language mode and on Linux libcrypto with SHA256. Run serially on an idle machine. The probes use exact source markers, so a ref with changed implementation may require adapting the harness. Check that the markers still measure the same operations before comparing.

## Scope

- The driver builds optimized copies of production Models and Diagnostics. Linux replaces observation, animation and security-scoped URL APIs with test shims and hashes via OpenSSL. Observation cost, Combine delivery, SwiftUI rendering, WebKit and device contention require separate Darwin or device checks.
- Each starting size uses deterministic synthetic URLs, 17 domains, 40% children, diagnostics off, one warm-up and five measured trials. Restore opens a new store on a freshly written JSON fixture. OS caches are warm. Durations use monotonic wall time in milliseconds, nearest-rank median, p95 from 20 samples and p99 from 100.
- Each trial opens 12 standalone tabs and 200 background children under one root. First/last halves are reported separately. It alternates 60 title and 60 URL changes, takes one snapshot, toggles collapse 40 times and selects 40 tabs while reading the expanded rows. Organizer, search and domain filtering run 40 times. Organizer measures filter misses using the production function or the earlier flatten/filter/set expression. The pre-Organizer ref only provides a synthetic comparator for that expression.
- Where supported the trial tags 100 children, edits 40 titles with a retained revision and Undo, checks the expected Undo outcome for the ref, reparents 100 children and undoes the operation, then closes and restores a tab. The pre-Organizer ref skips this block. Historical 1040409 rejects Undo after unrelated edits.
- The mixed workload ends with a synchronous flush. A separate writer test pauses before encoding, issues another 100 mutations, resumes and waits for the background completion. It requires two successful writes and checks the latest title by reopening the file. `busyDurable` spans the first mutation through completion, including the injected pause and run-loop polling. This is an application-level durability check, without power-loss simulation.

## Counters

The last trial prints two counts for the open phase (position rebuilds and incremental prepends), then counts for the entire mixed workload (position rebuilds, prepends, close/Undo URL deltas, list snapshot misses, flat row builds, encodes, successful writes). A position rebuild may reuse surviving URL entries. Ordinary one-tab URL changes, relationship patches and graph-only validation are outside the full position counter. Writer backlog is the maximum dirty minus acknowledged revision at capture during the separate burst. It is a revision gap, independent of queue depth.

`Tests/StateRegression.swift` separately checks the index and projection against rebuilds with seed `0xC0FFEE`, including restore, collision, stale edits and graph changes. The Combine publication assertion runs on Darwin. Keep these correctness checks separate from timing.

## Ownership

The newest-first array is authoritative. Tail offsets survive prepend, with array shifts still linear. Arbitrary replacements rebuild offsets. Only close and its inverse can supply a known URL delta. A list snapshot owns one last flat projection keyed by filter, chip and collapsed UUIDs. Selection and MRU are outside the row ordering. New snapshots drop that reuse, and memory warnings clear derived projections. The writer, editor and Undo may retain immutable values and trigger Swift copy-on-write on the next mutation. No extra writer, delayed persistence or async search is involved.

## Sparse resource catalog workload

Run the focused G2 workload against the Phase 03 base and a candidate commit.

```sh
python3 Tests/CorePerformance/run.py --catalog d39bc497c2001bfc4579fe8d082a4510ac2bba76 HEAD
```

Each size starts with deterministic tab IDs, 17 synthetic domains and 64 annotated exact URLs selected with seed `0xC0FFEE`. The base persists session metadata and the candidate explicitly saves those resources through the production API. The harness reports medians across five measured trials after one warm-up, with Diagnostics OFF. Candidate lookup reads both metadata and the resource reference by exact URL. The base comparator reads the equivalent metadata projection by tab ID. The explicit save metric includes atomic write acknowledgement and run-loop polling. The base session flush measures a different operation. Startup uses the same warm-cache fixture method for both sources. Run serially and report these as model timings.
