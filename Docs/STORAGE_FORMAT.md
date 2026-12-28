# MiniCC native storage format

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

Restore stages a validated browser snapshot and exact MCV members into `Documents/.minicc-datasets/<lowercase-uuid>/`. Each output file is reopened and compared before the operation becomes ready. A receipt identifies the source backup, prior generation (omitted for original Documents), prior browser checksum if available, and the result of checking prior Vault hashes. The prior root is kept intact. Incoming restore does not combine browser graphs or assets by URL.

The sole selection event is an atomic rename of a 36-byte lowercase UUID file to `Documents/.minicc-active-dataset`. The writer must be quiescent at confirmation and its revision must match preparation. The old store remains bound to its original directory. It disables persistence and the app requests a full restart, retiring its WebViews, Undo, CCCLB and callback state. The new process resolves the selector before startup or any write. It refuses a malformed selector, missing selected primary or symlink target. Before the rename, relaunch uses the old generation. After it, relaunch uses the fully validated new generation. Interrupted staging and prior generations are retained. This is a process-crash contract. Sudden power loss and LiveContainer behavior need independent verification.

Use rollback only offline with app processes stopped, in a verified copy of the container. Preserve the full original Documents layout and latest selected dataset before applying a rollback. For P08-to-P08 rollback, verify the receipt's prior browser checksum and the prior catalog-to-Vault references and point the selector atomically at that prior generation. When the prior generation is original Documents, remove the selector only from the isolated rollback copy after that verification. If the receipt records damaged data, use a separately verified portable backup for recovery. A damaged preimage remains available as evidence.

For older IPA rollback, restore the verified **dataset preimage corresponding to that IPA**, including the historic JSON, sidecar and applicable backups, in an isolated old-version container. Historical 1.4.0.5 has no selector and can ignore fields from later catalogs and overwrite a newer primary. Use the read-only archive preserved on migration for the matching original version, or a verified full container copy from before the upgrade. Keep all main/EA live datasets and all preimages intact until an explicit retention policy is approved.

## Compatibility policy

Stable readers keep supported data readable or migrate it with a verified preimage and independent tests. Schema changes require a data-contract reason. Unknown formats enter recovery and preserve evidence. Stable data is never silently downgraded. Derived indexes, cache and thumbnails can be rebuilt. The data owner and binary join must be carried through every supported migration. Future backup formats must carry compatibility and scope metadata.
