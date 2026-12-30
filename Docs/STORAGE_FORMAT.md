# MiniCC native storage format

## 2.0.0 Astra candidate

The candidate bundle is `local.minibrowser.cc.astra2`. Import a verified native package into a separate dataset. Keep the complete LAB container with its original binary. A JSON archive alone cannot recover deleted files. Do not run historical writers against a 2.x dataset.

Schema 1/2/3/5 readers remain supported. The first edit using the new media catalog writes schema 6. Opening the app does not require an eager rewrite. `MiniCC-before-media-v6` preserves the pre-edit JSON, backup and history sidecar when present. A collision preserves the earlier archive. The new writer uses the same atomic snapshot, revision acknowledgment, ownership and generation selector. The writer validates the graph and catalog on every save. On v6, three disjoint fields are encoded together and reused only on exact value equality. The other fields still encode on each dirty save. The result is a single JSON object. Saving still scales with the size of the browser dataset.

- `savedResources` has unique IDs and unique exact UTF-8 URLs. Optional `savedAt` records explicit saves. A navigation key never establishes ownership. For new metadata edits the current URL and temporary session metadata cannot collide. Moving or merging reassigns ownership without changing capture fields. Conflicting notes remain available in alternate notes.
- `vaultAssets` remains the list of MCV2 grids. The optional `locator` in new capture headers is private. On schema 5 the page must match the owner's URL. Schema 6 checks the ID independently of the original source.
- `media` is required on schema 6 only. Each entry has a UUID, resourceID, capture page, optional original media locator and parent UUID, creation date, format, optional duration in seconds, byte counts and SHA-256. Binary files use the existing lower-case UUID plus `.asset` inside MiniCC-Vault. Their payload is the unmasked local media. All URL and media data, including expiring tokens, are sensitive.
- Producers work on private temporary files. A `.txn` hard link protects each file being installed or retired. The catalog transaction includes all outputs, the promotion if necessary, and removal of replaced references. On failure the previous catalog remains authoritative. Acknowledgment precedes unlink. The writer releases any old backup references first. On explicit recovery, a committed ID keeps its asset, an absent ID loses only the matching transaction links. File type, device and inode are checked. A conflicting journal or ambiguous orphan is left for inspection. CCCLB retains its existing reservation and publish flow.
- Backup format MINICCB1 retains its limits. Schema 6 identifies the scope as `MiniCC browser and local media`. New binary members stream in chunks of at most 1 MiB with byte and digest checks on export, staging and activation. Missing or changed payloads fail verification. Integrity checks cannot authenticate a maliciously rebuilt package. Only import trusted local backups.
- To read an export outside the app, run `python3 Tools/extract_vault.py BACKUP NEW_DIRECTORY`. It emits a catalog and UUID-named media. MCV2 is decoded to JPEG. The export excludes browser tabs and settings and is for reading, not native restore. Use the original package for restore.

## Historical baseline

MiniCC 1.4.5.5 EA uses browser catalog schema 5, MCV version 2 and portable backup format 1. All checksums described here are unkeyed SHA-256. An attacker who changes both data and checksums can forge a package. MCV masking provides casual privacy when browsing files. URL, note and tag metadata remain readable.

## Browser data

The UTF-8 JSON file is `minibrowser_state.json`. Without a generation selector it resides in Documents. The optional `tabMetadataVersion` is absent in 1.4.0.5. Schemas 1 and 2 use the unified tag catalog, with session metadata represented separately in v2 where applicable. Schema 3 adds `savedResources`. Schema 5 adds mandatory `vaultAssets` and `vaultReservations` arrays. P07's rejected schema 4 and MCV1 are outside the supported set. An unsupported primary enters recovery without an automatic rewrite.

`tabs` is an ordered array with UUID `id` and optional `groupRootID` pointing to an existing root. The root has no parent. `activeTabID` is optional and, when present, points to a member of the array. Preserve source UUIDs and storage order. Bookmarks, bookmark folders, checked-list entries and browser settings are stored alongside the graph. `visitedHashes` maps normalized URL hash prefixes to numeric Foundation dates. A migrated dataset embeds this map and keeps its historical sidecar as a preimage. Standard UUID strings are accepted. Foundation date numbers measure seconds from 2001-01-01T00:00:00Z.

Resource identity has two parts. `id.rawValue` is a UUID local to the dataset. `url.rawValue` is the exact UTF-8 source URL, including query, fragment and path case. Navigation deduplication keys serve a different purpose. The Resource owns its `metadata` with note, ordered `tagIDs` and `alternateNotes`. Session records own the metadata for exact URLs without a Resource. A session record can be retained by live tabs, explicit tab IDs or accepted reservations. Each tag ID resolves in `tagCatalog`. Schema 5 prohibits duplicate Resource IDs, duplicate exact URL owners, duplicate asset IDs, duplicate reservation IDs, and overlap of committed and reserved IDs. A committed asset has `resourceID.rawValue` and `capture`. The capture source must equal the exact URL of the Resource. An asset ID is the preview job UUID. Identical images from separate jobs may have different asset IDs. The locator is `MiniCC-Vault/<lowercase-uuid>.asset`.

## MCV2 image container

| Offset | Size | Representation |
| --- | ---: | --- |
| 0 | 3 | ASCII `MCV`, hex `4d 43 56` |
| 3 | 1 | Version byte `02` |
| 4 | 4 | Unsigned big-endian length of the header |
| 8 | Header length | UTF-8 JSON object |
| Following header | `bytes` from header | Original JPEG bytes XORed with `a7` per byte |
| End minus 32 | 32 | Raw SHA-256 over all preceding bytes |

Header length is 1 to 65,536 bytes. Header keys as written are `id` (UUID string), `source` (object with string `rawValue`), `created` (Foundation date), `preset` (12 or 16), `validFrames` (1 to preset), `width` and `height` (1 to 4,096, with area at most 3,500,000), `bytes` (4 to 1,500,000), and `checksum` (standard Base64 encoding of the 32-byte SHA-256 of the original JPEG). The writer sorts JSON keys. A reader hashes the raw bytes on disk without reserializing. The exact source must be an HTTP(S) URL with a host and at most 8,192 UTF-8 bytes.

Check file type and size, magic and version, then verify the trailer before interpreting header or payload. Check the length and header fields and match the ID from the filename or catalog. XOR the payload in memory and check its length, JPEG markers `ff d8` and `ff d9`, and original checksum. The app additionally validates decodability and dimensions with ImageIO before publication or restore. A committed file must also match the entire catalog capture. A reservation binds the UUID and exact source to the original 32-byte trailer digest, recorded as Base64 in JSON by the separate catalog writer.

`Tools/decode_mcv2.py INPUT OUTPUT` validates the format and writes the original JPEG to a user-chosen new file. The optional `--asset-id UUID` compares the identity from the catalog. The utility checks integrity and JPEG markers. Image display tools can separately check pixel decoding. Use the utility on copies when retaining forensic evidence.

## Journals and acknowledgment

A staged save uses `<id>.save` and contains the MCV2 bytes. A complete staging file alone has no authority to create a Resource. The browser writer commits a reservation before publication. The reservation retains the exact session owner, including any later allowed edits to its metadata. The staged file and published `.asset` can share an inode. Recovery independently compares the digest recorded in the catalog. The browser writer commits Resource promotion and the asset reference together with removal of the reservation. Success is acknowledged from the persisted revision. A later cleanup unlinks the staging name.

A delete uses `<id>.delete` with four bytes `4d 43 44 01`. Commit removes the asset reference and keeps its Resource. Recovery removes stale references from the ordinary backup before unlinking the binary and marker. Unknown files, missing files, conflicting journal entries and unsupported bytes are reported and retained. Clear-all protects the authoritative session owner while any accepted reservation remains. Use Vault recovery to resolve the transaction. Normal close and Undo follow the existing tab policy.

## Portable backup format 1

The extension is `.miniccbackup`. The file is uncompressed and contains no subpaths to resolve. The exact layout is:

1. Eight ASCII bytes `MINICCB1`.
2. The browser JSON, followed by the exact bytes of each committed MCV2 member in inventory order.
3. The UTF-8 JSON manifest.
4. The 32-byte SHA-256 of the raw manifest.
5. The eight-byte unsigned big-endian manifest length.

Read the last eight bytes first. The manifest has `version`, `browserSchema`, `mcvVersion`, `appVersion`, `appBuild`, `created`, `snapshotID` (UUID of this consistent snapshot), `scope`, `exclusions` and `inventory`. The requirements are version 1, browser schema 1/2/3/5, and MCV2 if assets are present. The first member omits `asset` and describes browser JSON. Each following member has a UUID `asset` and uses the same `bytes` and `sha256` fields as the first member. `sha256` is Base64 for the 32-byte hash of the entire member. The total member lengths must equal the payload length. IDs in the inventory must equal the committed asset IDs in the catalog. The package stores no member-provided paths or filename extensions. Reject duplicate identities, a mismatched inventory, dangling references, incorrect sums or hashes, pending Undo and reservations. Browser JSON is bounded at 64 MiB, manifest at 4 MiB, inventory at 20,001 entries and the complete file at 32 GiB. Copy and verify one bounded member at a time.

The scope literal is `MiniCC browser snapshot and committed MCV assets`. The exclusions list emitted by version 1 is:

- `Extension scripts, storage and grants`
- `WebKit website data`
- `Keychain, security-scoped bookmarks and diagnostics preferences`
- `Legacy Basecore, diagnostics, caches, transaction journals and older snapshots`

The browser writer supplies an acknowledged snapshot with no pending Undo, promotion, reservation, or Vault mutation. The model blocks Vault writes while the package is prepared and verified. Later ordinary browser mutations proceed through their own revisions and do not change the captured JSON. The package is published only after a full verification read. Failed/canceled operations can leave a hidden partial file after process termination. It is outside the valid backup inventory.

## Restore and rollback contract

Restore stages the verified browser snapshot and exact MCV members in `Documents/.minicc-datasets/<lowercase-uuid>/`. The backup remains portable in format 1. Two internal files bind the staged instance to the verified import:

- `.restore-receipt` records the backup UUID and previous generation. An omitted previous generation denotes the original Documents root. The preimage fields fingerprint the prior primary, ordinary backup, historical sidecar and each bounded readable Vault member. Browser and Vault verification flags distinguish a verified rollback preimage from damaged evidence. Missing members remain missing in the preserved root.
- `.restore-seal` binds the generation UUID, verified manifest and SHA-256 of the receipt. The prepared operation keeps the original seal digest. Each digest uses the exact serialized bytes. Edits to staging or the prior dataset invalidate the prepared operation.

Confirmation revalidates the prior root and staging on the Vault queue. It compares preimage digests, validates the sealed inventory, rechecks browser graph and exact Resource ownership, and verifies the original MCV bytes against the manifest and catalog. It checks the prepared directory identity and compares file metadata around reads. Before selection, the main scheduler checks the operation token, cancellation, quiescent writer revision and current generation. It rechecks a fixed set of path identities and metadata through the selector rename. The old store can write only into its original directory and suspends persistence after selection.

The selector `Documents/.minicc-active-dataset` is replaced by atomic rename. A pending selector contains 36 ASCII bytes of lowercase generation UUID, one newline byte and the 32 raw bytes of the seal digest. A restart reads a pending selector and verifies the sealed generation on the Vault queue before applying its catalog or enabling any writer. It then atomically promotes the selector to a live 36-byte UUID. Kill before the first rename leaves the old selector in place. Kill after the first rename and before promotion repeats validation on restart. A failed pending validation leaves the selector and both roots available for explicit recovery. Later legitimate writes to a live generation follow the normal browser/Vault writer contract. Launch of a live generation uses the normal reader and does not rescan the sealed inventory.

The integrity checks detect supported corruption and external drift. The checks do not authenticate the filesystem against an actor who can rewrite the data and the expected digests. The handoff uses process-crash evidence. Sudden power loss and LiveContainer behavior require separate verification.

The prior root is retained. Restore can preserve a damaged bounded Vault member or a damaged browser-only primary with a supported fallback as evidence. The receipt records these cases as damaged. An unreadable Vault catalog, ambiguous journal or unbounded prior file can prevent an in-place restore. A separate test container can receive an independently verified portable backup.

Use rollback offline with MiniCC stopped, in a verified copy of the container. Preserve the latest selected dataset and the original Documents layout. Read the original receipt, verify the prior primary, Vault membership and digests, and confirm the preimage was verified. To select a verified prior managed generation, atomically set the selector to its 36-byte live UUID in the isolated copy. For the original Documents root, remove the selector from that isolated copy after verification. If the prior root is damaged, use a separately verified portable backup for recovery.

For older IPA rollback, restore the verified **dataset preimage corresponding to that IPA**, including the historic JSON, sidecar and applicable backups, in an isolated old-version container. Historical 1.4.0.5 has no selector and can ignore fields from later catalogs and overwrite a newer primary. Use the read-only archive preserved on migration for the matching original version, or a verified full container copy from before the upgrade. Keep all main/EA live datasets and all preimages intact until an explicit retention policy is approved.

## On-demand integrity inspection

The report shows three results. Browser primary inspection reads and validates the persisted JSON on the save queue and compares it to the writer's last accepted bytes. The writer separately reports acknowledged, pending, writing, failed or recovery state. Vault inspection verifies catalog membership and committed containers and reports pending reservations and journals. Each result describes the state observed during the check. A valid persisted primary can coexist with unsaved edits or a failed save. A healthy Vault can coexist with a corrupt browser primary.

## Compatibility policy

Stable readers keep supported data readable or migrate it with a verified preimage and independent tests. Schema changes require a data-contract reason. Unknown formats enter recovery and preserve evidence. Stable data is never silently downgraded. Derived indexes, cache and thumbnails can be rebuilt. The data owner and binary join must be carried through every supported migration. Future backup formats must carry compatibility and scope metadata.
