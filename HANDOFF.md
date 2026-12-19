# Handoff

Read this first when picking up the work. Keep it current: update it in the same push as the code it describes.

## Status (2026-12-18, stage 6 done)

- **Stage 3, load order, conflicts and backups: written 2026-12-18, needs a run on the phone.** Drag to reorder, conflicts page and per-mod conflicts, profiles, save backups and restore, check installed files. 15 unit tests pass and `flutter analyze` is clean locally.
- **Stage 2 confirmed on the phone (2026-12-18):** the test mod `test-mods/kmm-test-magenta-clothes.zip` (12 Basic Clothing TGAs, `p{f,m}bb{s,m,l}{01,02}`) loaded in KOTOR 1. So the game reads files that Shizuku's shell user writes into `override`, and TGA in override beats the packed textures on the mobile port.
- User only has KOTOR 1. KOTOR 2 work (stage 5) can't be tested on their phone.
- Stage 1, access test: done. The repo is public so GitHub Actions builds are free. Build setup matches the Flutter 3.50 template: Gradle 9.5, AGP 9.3.1, Kotlin 2.4.20, Java 17.
- The APK is built by GitHub Actions on every push to `main` and published as the **Latest test build** prerelease.
- **First device report (2026-12-18): KOTOR 1 passed.** Samsung SM-A376U, Android 16 (API 36), Shizuku 13 over wireless debugging, file service uid 2000, KOTOR 1 v1.0.43.
  - `/storage/emulated/0/Android/data/com.aspyr.swkotor/files` lists, writes, reads back and deletes. Contents: `currentgame`, `futuregame`, `gameinprogress`, `logs`, `saves`, `temp`, `swkotor.ini`. No `override` yet.
  - `/data/media/0/...` is not visible to the shell user on this phone; use `/storage/emulated/0` only.
  - OBB folder readable: `main.53.com.aspyr.swkotor.obb` (2.0 GB), `patch.53.com.aspyr.swkotor.obb` (432 MB).
  - KOTOR 2 not tested yet.

## Conventions

- Commits, pushes, PRs and their descriptions must not mention any AI assistant: not in the author, committer, message, trailers or text.
- Do as much as possible per push, and update this file with every change in direction.
- Never ship or commit any game file (APK, OBB, 2DA, TLK, etc.). Base files are read from the user's own install on their phone.
- Never modify the game's APK or OBB.

## How it works

```
Flutter UI (lib/)  --MethodChannel "kmm/shizuku"-->  MainActivity.kt
                                                       |  Shizuku.bindUserService
                                                       v
                                              FileService.kt (separate process,
                                              shell uid 2000 or root uid 0)
                                                       |  java.io.File
                                                       v
                                 /storage/emulated/0/Android/data/<game>/files
```

- `FileService` is a Shizuku user service: Shizuku starts it by class name with ADB or root rights, which is what lets it reach another app's `Android/data`. Every call returns a JSON string with `ok` and `error`.
- `MainActivity` forwards file calls on a background thread and answers on the main thread.
- `copyIn` / `copyOut` move files between app storage and the game: the app opens its own file and passes a `ParcelFileDescriptor`, because the service (another uid) can't open the app's private files. `copyIn` writes a temp file next to the target and renames it.
- The service is versioned (`SERVICE_VERSION` in `MainActivity`). Bump it whenever `IFileService` or `FileService` changes, or Shizuku keeps running the old one.

### Stage 2 data flow

```
Import: file picker -> ModArchive.kt (unzip/7z/rar, sha1 each file) -> files/mods/<id>/files/
        -> Mod added to files/mods.json (load order = list order)
Apply:  SyncPlan.build(mods, installed/<game>.json) -> copies + deletes
        -> Installer: backup game file if not ours -> copyIn; delete only files in the record
        -> record saved after every file (safe to stop mid-way and apply again)
```

- `ModLayout` (pure Dart, tested) finds *roots*: archive folders that directly hold override file types. `tslpatchdata`, `__MACOSX` and hidden folders are ignored. If two roots share a file name the mod has options and the user ticks roots on the details page; otherwise all roots are used. Override is flat, so files are installed by lowercase base name.
- Installer-only mods (`tslpatchdata/changes.ini`, no loose files) show as not supported until stage 4. Movies, modules (.mod/.rim/.erf), .tlk and music are listed as skipped.
- Delete safety: a recorded file is deleted only if its size still matches the record; otherwise it's left and reported.

### Stage 3 additions

- `SyncPlan.conflicts` holds the `Mod`s per shared file; `lostBy` / `wonBy` give one mod's view. `ConflictsPage` lists them all.
- `Profile` (`lib/src/mods/profile.dart`) stores order, enabled ids and chosen roots in `profiles.json`. Applying a profile only changes the list; the user still taps Apply. New mods go to the end, off.
- `GameTools` (`lib/src/mods/game_tools.dart`): `check()` compares the install record with the folder listing. Missing files get `sha1 = SyncPlan.missing` so the next plan copies them again and the `backedUp` flag survives. Changed files (size differs) are reported and left. `backupSaves` walks `files/saves` and `copyOut`s every file into `save-backups/<game>/<timestamp>/`; `restoreSaves` `copyIn`s them back (same slot names replaced, others kept).
- The mod list is a `SliverReorderableList` using `onReorderItem` (the index is already adjusted for the removed item).
- Release builds use R8; `android/app/proguard-rules.pro` keeps `FileService` and the AIDL classes, since Shizuku loads them by name.

## File map

| Path | What it is |
| --- | --- |
| `lib/main.dart` | App entry and theme |
| `lib/src/mods_page.dart` | Main screen: mod list, load order, plan card, apply |
| `lib/src/mod_details_page.dart` | One mod: kind, option folders, files, skipped files, rename |
| `lib/src/mods/mod.dart` | `Mod` and `ModFile` models (JSON) |
| `lib/src/mods/layout.dart` | Works out roots, options, installer, skipped files |
| `lib/src/mods/sync_plan.dart` | `InstalledFile` record and the copy/delete plan |
| `lib/src/mods/mod_store.dart` | mods.json, install records, backup paths in app storage |
| `lib/src/mods/installer.dart` | Runs a plan through Shizuku with backups |
| `lib/src/mods/profile.dart` | Saved setups |
| `lib/src/mods/game_tools.dart` | Check installed files, save backups and restore |
| `lib/src/conflicts_page.dart` | All shared files and their winners |
| `lib/src/profiles_page.dart` | Save, switch and delete profiles |
| `lib/src/save_backups_page.dart` | Back up, restore and delete save backups |
| `lib/src/access_test_page.dart` | Stage 1 screen (menu > Access test) |
| `lib/src/access_test.dart` | The access test steps and result summary |
| `lib/src/shizuku_bridge.dart` | Dart side of the method channel |
| `lib/src/games.dart` | Game packages, folders, path helpers |
| `android/app/src/main/aidl/.../IFileService.aidl` | Interface of the Shizuku file service |
| `android/app/src/main/kotlin/.../FileService.kt` | File operations run with Shizuku rights |
| `android/app/src/main/kotlin/.../MainActivity.kt` | Channel handler, permission, service binding, file picker |
| `android/app/src/main/kotlin/.../ModArchive.kt` | Archive import: zip, 7z (commons-compress + xz), RAR 4 (junrar) |
| `android/app/src/main/AndroidManifest.xml` | Shizuku provider, package visibility queries |
| `.github/workflows/build.yml` | Analyze, test, build APK, publish prerelease |
| `test/games_test.dart` | Unit tests for paths and result summary |
| `test/mods_test.dart` | Unit tests for layout detection and the sync plan |
| `docs/plan.md` | The full staged plan and research findings |

## Things to watch

- **Which path to write through.** Always `/storage/emulated/0/...`; `/data/media/0` wasn't visible on the user's phone.
- **minSdk is 26** (Android 8) because commons-compress's 7z reader uses `java.nio.file`.
- **RAR 5** isn't supported by junrar; the app says so and asks for a repack.
- **R8 and the archive libraries.** `proguard-rules.pro` has `-dontwarn` lines for optional codecs. If a release build fails with missing classes, add them there.
- **KOTOR 2 package name.** Play Store and OBB use `com.aspyr.swkotorii`; older guides say `com.aspyr.swkotor2`. The app checks both.
- **Signing.** CI signs with a cached debug key so builds install over each other. If the cache expires (7 days unused), the next build needs an uninstall first. Add a real release key as a repo secret before any public release.
- **Shizuku on Android 16.** There is an open report of Shizuku-enabled file managers failing on Samsung Fold 7. Root and a PC copy are the fallbacks in the plan.

## Stage 4: game file formats (our own code)

- `lib/src/patcher/formats/`: `binary.dart` (little-endian reader/writer, Latin-1 text), `res_type.dart` (type numbers and extensions, `ResKey`), `twoda.dart` (binary V2.b and text V2.0, edit helpers), `tlk.dart` (V3.0), `ssf.dart`, `gff.dart` (V3.2, all field types, backslash paths), `erf.dart` (ERF/MOD/SAV/HAK and RIM), `key_bif.dart` (chitin.key and BIF, read only).
- Written from the format descriptions only. Writers are deterministic, so read, write, read, write gives the same bytes (tested). They aren't checked yet against files written by the game's own tools.
- GFF type 18 (StrRef) is stored as a 4-byte size plus the value. Check this against a real KOTOR file in stage 5.
- `lib/src/patcher/base_files.dart` + `base_files_page.dart` (menu: Base game files): looks in `files/` (2 levels, skipping saves/override/dlc) and the OBB folder. An OBB that starts with `PK` is read as a zip through the service (`head`, `zipList`, `zipExtract`, SERVICE_VERSION 3). Copies dialog.tlk and every 2DA listed in chitin.key into `base/<game>/` in app storage, with a manifest. Where the Android port really keeps these is not confirmed yet; the page shows what it found.
- CI now builds the APK only on a manual run (owner asked for no new builds until stage 6). Pushes run analyze and tests.
- 28 tests pass at the end of stage 4.

## Stage 5: changes.ini installer (our own code)

- `lib/src/patcher/ini.dart` (case-insensitive INI), `namespaces.dart` (install options from namespaces.ini), `patcher.dart` (the engine). Sections run in this order: TLKList, InstallList, 2DAList, GFFList, CompileList, HACKList, SSFList. Tokens: `2DAMEMORY<n>`, `StrRef<n>`; `****` is an empty cell; `high()` is max+1.
- Inputs for a file: override (what earlier mods made) first, then the clean base copy (2DAs only), then the mod's own tslpatchdata.
- `lib/src/patcher/patch_runner.dart`: on every Apply, runs each enabled installer mod in load order from the clean base files. Output and `log.json` go to `<app files>/patched/<game>/<mod id>/`. A failed installer leaves nothing behind and is reported in the apply result. `lastOutputs` lets the mods page preview the plan without running.
- `Mod.patchOption` (saved, and kept in profiles) picks the namespaces option; `Mod.patcherDir` finds the tslpatchdata folder. Installer-only mods are now installable. `WantedFile.source` points the installer at patched output.
- ModDetailsPage shows an option picker and the last install's warnings, errors and full log.
- Not done yet: CompileList only uses a ready .ncs shipped with the mod (stage 6 adds the compiler). Changed modules are saved but not installed (stage 7). dialog.tlk goes into override with a warning, untested on Android. GFF type 18 and the HACKList format are still unverified against real files.
- Files that the user put in override by hand are not read as inputs.
- The Kotlin changes from stage 4 are not compiled yet: the next APK build (after stage 6) is their first check.
- 40 tests pass.

## Stage 6: NWScript compiler (our own code)

- `lib/src/nwscript/`: `lexer.dart` (tokens, `#include`; other `#` lines skipped), `ast.dart`, `parser.dart` (full statement and expression grammar, structs, default arguments, `?:`), `compiler.dart` (types, constants, code), `ncs.dart` (opcodes, writer with jump labels, disassembler).
- nwscript.nss gives the engine routine numbers (order of its prototypes) and constants (its variables). Only functions reachable from main/StartingConditional are compiled.
- Calling convention: caller pushes the return slot, then arguments last to first (first argument on top); the callee removes its arguments and locals before RETN. Action arguments use STORE_STATE (type byte 0x10) + JMP over the saved code + RETN.
- Globals: RSADD all globals, SAVEBP, then run their initialisers with CPDOWNBP, then JSR main, RESTOREBP, MOVSP. StartingConditional gets an int slot first and the result is copied down into it.
- Patcher CompileList now compiles the mod's .nss (includes from the mod first, then the game's base copy). On a compile error it falls back to a ready .ncs in the mod, else skips and logs it.
- Base copy now also takes every .nss from the BIFs (nwscript.nss and include files) into `base/<game>/nss/`. Users who copied base files before this need to copy them again.
- `test/nwscript_vm.dart` is a small interpreter used only in tests. It shares the compiler's reading of the format, so it checks stack bookkeeping, not the game.
- Unverified against the game (check by comparing with a game .ncs, or on device): SAVEBP order (we assume BP is set to the top of the globals, then the old BP is pushed; global offsets are `pos - globalsSize`), STORE_STATE's first number (we give the globals size), OBJECT_SELF = CONST object 0 and OBJECT_INVALID = 1, vector `==` is refused.
- 53 tests pass.

## Fix after the stage 6 build

- On the phone, Base game files failed with "Transaction failed on small parcel": a long list (the OBB's zip index) was sent back as one binder reply, which has a size limit (about 1 MB) and can kill the service.
- `list` and `zipList` now stream their entries as a JSON array into a temp file the app passes (`listTo` = 13, `zipListTo` = 14; old 2 and 11 removed). MainActivity reads the file and gives Dart the same reply as before, so Dart is unchanged. SERVICE_VERSION 4.
- A failed OBB listing is now a note on the page instead of stopping the scan.

## Next

- One manual APK build (Actions, Check and build, Run workflow) to check stages 4 to 6 on the phone, including the Kotlin service changes that haven't been compiled yet.
- Stage 7: install module archives (`modules/`) if the Android port reads them. Stage 8: real-mod testing and polish.
- Later: movies folder if the port reads it, a real database (drift) if mods.json gets slow, export save backups out of app storage. See `docs/plan.md`. The owner chose to write the patcher from scratch: don't read or copy PyKotor, HoloPatcher or TSLPatcher code. Needs clean base 2DA/TLK from the user's own install.

## Build notes

- Maven Central sometimes answers 429 (too many requests) during the Gradle download step. Rerunning the job fixes it.

## Fix: base files from the Android OBB (no BIF files)
- The Android port's main OBB holds chitin.key and dialog.tlk at its top level but no .bif entries.
- Look for base files now also collects loose .2da and .nss files from the OBBs (patch OBB wins over main), and notes each zip's layout (top file types and top folders) plus what chitin.key lists and how many of its BIFs are on the phone.
- Copy works when either BIFs are found or loose 2DA tables exist. Loose files go into base/<game>/2da and nss.
- Next: read the layout notes from the device to learn where the 2DA tables really live if none are loose.

## Base files from .bzf archives
- The user's notes showed the main OBB holds 26 .bzf files (one per BIF in chitin.key) and no loose tables.
- .bzf = a BIF with the same header and resource table, but each resource is an LZMA stream that runs up to the next resource's start. Table sizes are the unpacked sizes.
- `formats/lzma.dart` is our own LZMA1 decoder (range coder, literals, matches, reps, end marker). Tested against Python's lzma output (test/fixtures/lzma).
- `BifFile.read(bytes, compressed: true)` and `BifFile.unpack` try, in order: 5-byte properties header, properties plus 8-byte size, bare stream with lc3 lp0 pb2, then the same until the end marker. The first that gives exactly the listed size wins. The real layout on the device is still unconfirmed.
- The scan maps data/x.bzf to x.bif. Copy checks each 2DA starts with "2DA" and keeps per-archive warnings in the manifest, shown on the Base game files page. If nothing copies, the error lists the first problem with a hex dump.

## Patching files inside the game's own modules
- Tested with the Axoli Endar Spire Skip mod (CC0; its changes.ini is in test/fixtures). It patches end_trask01.dlg with `!Destination=modules\end_m01aa_s.rim`.
- On the phone the game's modules are inside the main OBB, which we never change. So when a GFFList or InstallList destination is a module the mod doesn't ship, the file goes to override instead. The game reads override before modules. The mod's own readme says the same.
- The GFF starts from: this run's override copy, then an earlier mod's output, then the game's copy inside that module (`PatchIO.baseModuleFile`), then the mod's own file.
- Base files: the scan records every .rim/.mod/.erf in a modules folder (`BaseScan.modules`, saved as 'modules' in the manifest). `BaseFiles.moduleArchive(name)` fetches one from the OBB the first time and keeps it in base/<game>/modules/. The installer passes it to PatchRunner as `baseModule`. Base files copied before this build have no module list, so they must be copied again.
- Mods that ship their own .mod/.erf still get it rebuilt as before (not installed yet: stage 7).

## Apply button for installer mods
- "Apply to game" used to show only when loose files had changed, so a switched-on installer mod that had never run gave no Apply button. It now shows whenever an installer mod is switched on, with a line saying how many run on apply. New mods still start switched off; the message after adding one says to switch it on first.

## Installer coverage push (aim: install any PC or Android mod)
- Base files on demand: copyIn keeps chitin.key and saves a 'bifs' map (BIF name to file or OBB entry). `BaseFiles.resource(name)` reads any base resource from its BIF/BZF (cached in base/<game>/bif/). Installer passes it to PatchRunner as `baseResource`; `PatchIO.base` falls back to it.
- Starting copy for GFF/SSF/HACK (`_startingCopy`): this run, then earlier mods in override, then the mod's copy, then the game's base copy. `!ReplaceFile=1` starts from the mod's copy.
- TLKList: `AppendFile#=x.tlk` (section `StrRef#=line`) and `ReplaceFile#=x.tlk` (section `dialogLine=line`).
- GFFList: `2DAMEMORY#=!FieldPath` in AddField sections; `2DAMEMORY#=Field\Path` in a file section stores that field's value; `Path=` and modify keys take tokens; `StrRef` field type.
- HACKList: hex offsets (0x..), `u8:`/`u16:`/`u32:` value sizes (16-bit default), hex values.
- InstallList: `!SourceFolder`. Other game folders (streamwaves, movies, lips...) are inside the OBB on the phone, so they are skipped with a clear warning.
- [Settings] Required: a missing file is a warning (hand-placed override files aren't known to the app).
- Several installer folders in one archive (each with changes.ini or namespaces.ini) become install options (`Mod.installerDirs`, `PatchOption.root`, ids are `folder|option`).
- Tests: 65 pass.
- Still open: mods that ship whole modules (.mod/.rim) or files for streamwaves/movies need proof of where the Android game reads them.

## New areas, music, sound, voice, movies and lip-sync
- Install keys: a bare lower-case name still means override (old install records keep working). Other
  folders use a path under the game's files folder: `modules/x.mod`, `lips/x_loc.mod`, `movies/x.bik`,
  `streammusic/x.wav`, `streamsounds/...`, `streamwaves/<sub>/x.wav`, `streamvoice/...`.
- `layout.dart`: `destinationOf(path)` picks the folder from a folder name in the archive path (last
  match wins; `override` stops the search), else by type (.mod/.rim/.erf to modules, .bik to movies),
  else override. Its root is the archive folder above the data folder, so option folders still work.
  `dataFolders` lists the types each folder takes; `folderOfKey(key)` names the folder.
- Installer, check and backups use `files/<key>` for keys with a `/`; folders are made first.
- Patcher: InstallList to lips, movies and the stream folders goes to `PatchResult.folders`; modules the
  mod ships or makes are now installed (`modules/<name>` keys). A module an earlier mod installed is
  changed in place, as the PC installers do.
- Mods imported before this build keep their saved folder picks, so a new folder such as the top level
  for `Movies/` stays off until it's ticked in the mod's details (or the mod is added again).
- Game folder test (menu): writes a 2 s 440 Hz tone under every OBB `streammusic/*.wav` name and copies
  `end_m01aa.rim`/`end_m01aa_s.rim` from the OBB into `files/modules` with every dialog line set to a
  test line. Only new files are written; the record is `<app>/folder_test/<game>.json`; Remove deletes
  them when the size still matches. It warns when override holds one of the dialogs.
- Not yet known on the phone: whether the game reads any of these folders from `files/`. The folder test
  answers that for music (and so likely the other stream folders) and modules. Movies aren't tested.

## Folder test result 1 and music follow-up
- Phone result (Dec 18): `files/modules` works (Trask showed the test line). The menu music did not change.
- Second music test: steady tone in `files/streammusic` (and the OBB's exact spelling if it differs),
  beeping tone under the same names in override. Which one plays tells where music is read from.
- Game folder report (button on the folder test page, with Copy): OBB folder spellings and counts,
  music names, the smallest music file's format and first bytes, the game's files folder listing, and
  path-like text from the game's native libraries (`apkInfo` method channel gives APK, splits and lib dir;
  libraries are read through Shizuku, scanned on another isolate, then the copy is deleted).
- Next: pick the music route from the report and the test, then point the installer's stream folders at it.
- Phone result 2 (Dec 18): normal music everywhere, so neither `files/streammusic` nor override is used for
  streamed music. OBB music is 8-bit mono 22050 Hz PCM WAV. The game streams through FMOD with its own
  OBB readers (`g_fmod_mainObb`, `g_fmod_patchObb`, `ObbFile::RWFromFile`). The first code scan stopped
  at 600 symbol names; it now skips C++/Java symbols, scans whole files and sorts real paths first.
- Report now also shows swkotor.ini (PC uses its [Alias] section for folder paths), the last 3 logs
  (matching lines and the tail), override and logs listings, movie names and OBB top-level files.
- Report 3 (Dec 18): swkotor.ini has no [Alias] section. libKOTOR.so builds stream paths as
  `HD0:STREAMMUSIC\%s`, `HD0:STREAMSOUNDS\%s`, `HD0:STREAMWAVES\%s` (and `\%s\%s\%s`), `HD0:MOVIES`, while
  modules, lips and movies also have lowercase defaults (`.\modules`, `.\lips`, `.\movies`, `MOVIES:%s`).
  Lowercase `files/modules` works, so the stream folders most likely need capitals: `files/STREAMMUSIC`.
- `gamePathOf(key)` in layout.dart spells stream folders in capitals for the installer and the check;
  install keys stay lowercase. Folder test 3: steady tone at `STREAMMUSIC/<obb name>`, beeps at
  `STREAMMUSIC/<NAME IN CAPITALS>`; legal.bik copied over `movies/aspyr.bik` and `MOVIES/biologo.bik`.

## Folder test 3 result and the OBB music test

- Shared storage is case-insensitive: files/STREAMMUSIC and files/streammusic are one folder, so
  `gamePathOf` capitals change nothing. With tones and movies confirmed in the folders, KOTOR played
  normal music and normal logos. Stream music, sounds, voice and movies come only from the OBB.
  Modules (files/modules) do load.
- With the user's yes, an OBB test was added (`lib/src/mods/obb_test.dart`, page: Game folder test):
  - the original patch OBB is copied into the app (`<app>/obb_test/<game>/`), the restore record is
    written, then a copy gets a 20 s tone (8-bit mono 22050 Hz, fmt 18 + fact, like the game's music)
    under every `streammusic/*.wav` name from the main OBB, and legal.bik under `movies/01a.bik`
    (only in the main OBB), and replaces the patch OBB;
  - "Put the original OBB back" copies the kept original back and checks its size.
- `lib/src/mods/zip_rebuild.dart` (replaced zip_append): our own zip rebuilder. Copies every entry of
  the source byte for byte (compressed or not, data descriptors kept) except the names being replaced
  (case-insensitive), then adds new stored entries, writes a new directory and end record. Refuses zip64.
- Next: if the tone plays, music/sound/voice/movie mods install by adding entries to the patch OBB
  (with the kept original for uninstall); otherwise those mod types stay skipped.

### OBB test 1 result and test 2

- Result 1: the tone plays in game, so the game reads music from the patch OBB ahead of the main OBB.
  The main menu was silent (the test file was found; likely the 20 s tone ended before the menu).
  The legal notice under movies/01a.bik (main-only name) never showed.
- Test 2: 30 s tone for numbered tracks, 90 s for other names (maybe the menu theme); legal.bik also
  replaces aspyr.bik and biologo.bik inside the patch OBB (rebuild, not append); the result page lists
  every music name.
- CI: the concurrency group now includes the event name, so a push run no longer cancels a hand-started
  APK build.

### Music, sound and voice mods go into the patch OBB (user said yes, 2026-12-18)

- `layout.dart`: `obbFolders` = streammusic, streamsounds, streamwaves, streamvoice; `isObbKey(key)`.
  `gamePathOf`/capital folders removed (shared storage is case-insensitive).
- `obb_mods.dart` `ObbMods.sync(wanted)`: first time keeps the original patch OBB in
  `<app>/obb_mods/<game>/<patchName>` + `record.json` (patchName, originalSize, writtenSize, entries
  name→"modId:sha1"). Each change rebuilds from the kept original plus wanted files (ZipRebuilder reads
  File sources streaming), copies in, checks size. Empty wanted → original goes back, kept copy deleted.
  Patch OBB with another name or size than written → treated as a game update: becomes the new original.
  Refuses while the OBB test is in; the OBB test refuses while mod audio is in.
- `installer.dart`: OBB keys skip the per-file copy/delete; one "Updating music, sound and voice in the
  patch OBB" step syncs all wanted OBB keys, then records them. First run deletes leftovers that older
  builds put in files/streammusic etc. `game_tools.check` marks OBB keys missing when `holds()` fails.
- Movies still go to files/movies, which the game doesn't read; decide after OBB test 2 (logo swap).
- Tests: test/obb_mods_test.dart (fake device bridge), test/obb_test_test.dart.

### OBB test 3 (real track)
Test 2: the tone played in game, the main menu stayed silent, and the BioWare logo showed as normal.
Test 3 puts the smallest numbered game track over 150 KB (taken from the player's main OBB) under every music name in the patch OBB, so the same piece plays everywhere.
It also lists the sound format of that track and of up to 12 tracks that aren't plain numbers, read from their headers.
If the menu then plays that track, our generated WAV was the problem. If the menu stays silent, the menu reads its music some other way.

### UI cleanup
- `lib/src/ui/theme.dart`: one dark theme for the whole app (navy background, gold accent, rounded cards, AppColors).
- `lib/src/ui/widgets.dart`: shared pieces every screen uses: SectionTitle, Notice, StatusPill, Panel, ProgressPanel, EmptyState, StepList, BulletList, ReportPanel (Copy and Share buttons), confirm(), showSnack().
- Share goes through the `shareText` method on the `kmm/shizuku` channel (Android share sheet); if it fails it falls back to Copy.
- Main screen: game card with status pills, apply card with counts, mod rows with a drag handle, icon, switch and menu. Tools moved to a side menu (Mods, Game, Diagnostics).
- Every result, report and log (OBB test, folder test, folder report, access test, installer log, apply problems) is in a ReportPanel.
- New app icon (layers in a gold hexagon) and a matching splash.

### OBB test 3 result and test 4
- Test 3 result: numbered streammusic tracks (01b, 03a, 04 ... 57) are plain 8-bit mono 22050 Hz PCM WAV, and their data chunk size reads 0. Named tracks (al_*, mus_*, credits, evil_ending) are raw MP3 data stored under a .wav name, with no RIFF header.
- The menu theme is a named track, so a PCM file under its name is likely why the menu went silent.
- Test 4 puts the smallest numbered track under numbered names and the smallest mus_ MP3 track under named names.
- If the menu then plays, the installer has to give each name the format the game uses for it. PC music mods ship a .wav with a short fake WAV header in front of MP3 data, so that header must be stripped for named tracks. A PCM file for a named track would need an MP3 encoder.

### OBB test 4 result and audio fixes
- Test 4: the main menu played the MP3 test track. Test 3 showed it plays a plain PCM WAV too. So the menu reads the patch OBB, and both kinds work under any music name. Our generated tone was the only file that didn't play in the menu; the cause is unknown and it doesn't matter for real audio.
- `lib/src/mods/audio_fix.dart`: finds MP3 data hidden behind a made-up WAV header (PC mods), checking real MPEG layer III frames, and writes a raw MP3 copy to `obb_mods/<game>/audio/`. Raw MP3, ID3 MP3 and real WAV files go in unchanged.
- `ObbMods.obbNameOf`: install keys ending .mp3 go in under .wav names, and names follow the spelling of the game's own entries in the main and patch OBBs (or of their folder, for new files).
- Next: the user puts the original OBB back and tries a real music mod with Apply. Movies (logos, opening movie) are still to be confirmed.

### Menu theme confirmed, and the sound/voice/movie report
- A user mod with an MP3 as `streammusic/mus_theme_cult.wav` played on the main menu, so mus_theme_cult is the menu theme and the music route is done.
- `AudioFix.prepare` now also takes MP3 tag blocks off (ID3v2 at the start, ID3v1 `TAG` at the end), raw or behind a fake WAV header, since the game's own tracks have none. `AudioFix.skipId3` reads the tag size.
- Game folder report (`FolderTest.report`) now lists, for every top folder in each OBB other than music and movies (streamwaves, streamsounds, lips and the rest): file count, file types, subfolders, a few names, and the format and first bytes of three audio samples (smallest over 2 KB, middle, largest up to 8 MB).
- It also walks the whole `Android/data/com.aspyr.swkotor` folder (saves skipped) and lists game-type files with sizes, to find where movies are kept, since the patch OBB logo swap changed nothing.
- Next: read the report from the phone, then give sound and voice mods the format the game uses, and choose the movie route.

### Built-in Wireless debugging (Shizuku no longer required)
- The user asked to drop the need for the Shizuku app. The app now pairs with Wireless debugging itself and starts its own helper process with shell rights, the way Shizuku does. Shizuku still works as a fallback.
- Library: libadb-android 3.1.1 from JitPack, used under its Apache 2.0 option, with conscrypt-android 2.5.3 and bcpkix-jdk15to18 1.81 (matches libadb's BouncyCastle). JitPack is added to `android/build.gradle.kts`.
- `AdbManager.kt`: the app's ADB client. RSA key and self-signed certificate made once, kept in noBackupFilesDir/adb.
- `AdbDiscovery.kt` (`AdbServiceWatcher`): finds `_adb-tls-pairing._tcp` and `_adb-tls-connect._tcp` with NsdManager, and only accepts services whose address belongs to this phone. Connections go to 127.0.0.1.
- `PairingService.kt`: foreground service (specialUse) with a notification that has an "Enter code" reply box, so the Settings pairing screen stays open. It pairs, then starts the helper.
- `Helper.kt`: `HelperMain` is started with `CLASSPATH=<apk> setsid app_process … HelperMain <port> <token> <version>`, logs to /data/local/tmp/kmm_helper.log, and serves `FileService` on 127.0.0.1:41877. Every connection must send the app's random token (kept in the app's private prefs). `HelperClient` implements `IFileService` over that port (one connection per call, file data in chunks), so the rest of MainActivity is unchanged. The version is protocol + app lastUpdateTime, so an app update replaces an old helper.
- MainActivity: `status` now runs off the main thread and adds helperRunning, adbPaired, wirelessDebugging. `bind` uses the helper when it answers, Shizuku otherwise. New calls: helperStart, helperStop, pairStart (asks for notification permission), pairManual(port, code), openDeveloperOptions.
- Dart: `ShizukuStatus.ready`, bridge methods, `lib/src/access_setup_page.dart` (side menu > Game > Game file access). On Apply the app turns the helper on by itself when it's paired.
- After a phone restart, Wireless debugging must be on again (Android turns it off without Wi-Fi), and the helper is started again on the next Apply.
- Not yet tested on a phone.

## Game folder report on the current app (Dec 18)
- Main OBB: `streamsounds` 970 raw MP3 (LAME, MPEG-2 layer 3, 22050 Hz mono, no WAV header). `streamwaves`
  13797 voice lines in `streamwaves/<area>/<conversation>/<name>.wav`, all MP3 behind the PC-style fake WAV
  header (RIFF, fmt 18, fact, data 0). Same two forms the music test showed both play, so mod sound and voice
  go into the patch OBB the same way as music, through AudioFix.
- `lips`: 123 `<module>_loc.mod` ERFs in the main OBB. Loose `.lip` files go to override, as on PC.
- Patch OBB has its own `override` (71 .gui, 427 .tga, 6 .dlg), including the Android menu art
  `and_main_bg.tga` and `and_main_logo.tga`. files/override is proven (clothes test), so a menu restyle can
  be a plain override mod with those names.
- Patch OBB `movies` holds `aspyr.bik`, `biologo.bik`, `leclogo.bik`, `legal.bik`, but the game plays no logos
  at launch (the user confirmed, unmodded). The code has `s_playIntoMovies`, `Disable Movies` and
  `Movies Shown` strings; turning the logos on through swkotor.ini is untested. Opening movie `01a.bik` is
  main-OBB only; a patch OBB copy never showed (test 2).
- The whole `Android/data/com.aspyr.swkotor` folder holds only swkotor.ini and empty working folders, so
  nothing else is read from there.
- `obbNameOf` now maps `streamvoice/` to `streamwaves/`, and a voice or sound file whose path doesn't match
  goes to the game's file of the same base name (flat PC voice mods land in the right area folder).

## Mod line on the main menu, and Play KOTOR (Dec 18)
- `lib/src/mods/menu_note.dart`: on every apply, finds the main menu layout among the patch OBB's
  `override/*.gui` (a GUI with BTN_NEWGAME and BTN_LOADGAME; names with "main" checked first, cached in
  `menu_note/<game>.json` by entry count), copies it, adds label `LBL_KMM_MODS` (cloned from a label in the
  menu, BORDER/HILIGHT removed, ALIGNMENT 17, bottom left, half width, two lines) and writes it to
  files/override. Text: "KOTOR Mod Manager: N mods on" and the latest three by addedAt. Removed when no
  mod is on. Skipped when a mod ships the same .gui or a file the app didn't write is there.
- Untested on the phone: whether a .gui in files/override beats the patch OBB's, and whether "\n" breaks
  lines in a label. If the menu breaks, Remove all / turning every mod off takes the file out.
- Play button on the plan card ("Play KOTOR", or "Apply and play KOTOR" with changes): runs apply, then
  `launchGame` (getLaunchIntentForPackage). It doesn't start the game when the apply had problems.

## Patcher fixes from Jedi from the Start 1.4.0 (Dec 18)
- Its log failed at `dan13_belaya.dlg: field "2DAMEMORY131" not found` and skipped `StrRef39025` in the
  replace section of append.tlk.
- GFF: a 2DAMEMORY token on the left whose slot was set by `!FieldPath` now means "set the field at that
  path" (`pathSlots` tracks such slots; any other way of setting a slot clears it). So
  `2DAMEMORY130=2DAMEMORY131` sets a link's Index to a new entry's ListIndex.
- TLK replace sections: `StrRef<n>=<line>` overwrites dialog.tlk line n.
- The store-a-field error now names the whole line and what the token held, for the next log.

## Nexus Mods and Deadly Stream (Dec 18)

- **Get mods page** (drawer, `lib/src/nexus_page.dart`): sign in with a personal Nexus API key, Premium downloads by mod page link or number, update checks, and links to Deadly Stream and Nexus in the browser.
- **API client** `lib/src/nexus/nexus.dart`: `NexusClient` (v1 API, headers `apikey`, `Application-Name: KOTOR Mod Manager`, `Application-Version`), `NxmLink`, `parseModRef`, `NexusFileList.newestFor` (follows `file_updates`), `NexusAccount` (key in `noBackupFilesDir/nexus.json`, never in the repo or on a server). Calls happen only when the user presses something.
- **Downloads** `lib/src/nexus/downloads.dart`: `download_link.json` (free accounts pass `key` and `expires` from the nxm link), then Kotlin `Downloader.kt` fetches over https only (redirects must stay https, file name sanitized) and `ModArchive.importArchive` extracts. `Mod.nexus` (`NexusSource`: modId, fileId, version, fileName) is saved in mods.json. A file that the author's replace links make newer than a mod you have takes its place via `ModStore.replace`.
- **Android intents** (AndroidManifest): `nxm` scheme (VIEW, BROWSABLE), and VIEW/SEND for zip, 7z, rar and octet-stream. `MainActivity.keepIncoming` holds one item until Dart calls `takeIncoming`; `onNewIntent` nudges Dart with `incoming`. Download progress goes to Dart as `downloadProgress` (`ShizukuBridge.downloadProgress` stream).
- **Not confirmed on a Nexus page**: which downloads a free account may get through the API, and the exact address of the API key settings page (`next.nexusmods.com/settings/api-keys`). Untested on a phone.
- **Public release**: a personal key is for personal use. Before a public release, register the app with Nexus Mods (the user emails them).

### Jedi from the Start, end to end (Dec 18)
- The mod's `source/` folder (48 .nss) is the author's script source; the details page now calls these "Extra files" for installer mods and shows "What its installer does" from changes.ini (`lib/src/patcher/installer_summary.dart`).
- `dan13_zhar.dlg` has `2DAMEMORY223=2DAMEMORY213`, but 223 is never set by `!FieldPath` (the only such line in the mod). A token with no field path on the left now just takes the right token's value and path-ness, with an info line.
- With the user's zip (not in the repo), the whole changes.ini ran to the end with no warnings, using a fake dialog.tlk and the mod's own 2DA copies.

### Game areas as .rim files (Dec 18)
- The phone test proved `files/modules/end_m01aa_s.rim` wins over the OBB, but nothing shows the Android game reads PC-style `.mod` files. Jedi from the Start installed 18 `.mod` files and the user saw no change.
- `lib/src/mods/module_convert.dart`: a `modules/<name>.mod` install key is written as `modules/<name>.rim` and `modules/<name>_s.rim` (every resource in both; area files first in the main one). Install records keep the `.mod` key; remove and check handle the two files. On Apply, `.mod` files from older builds are deleted and the area put in again as `.rim`.
- Still unknown: whether the game reads `dialog.tlk` from override. If new dialog choices show wrong text, it likely needs the patch OBB (ask the user first: only music, sound, voice and tests are approved for OBB changes).

### New dialog lines written into the files that use them (Dec 18)
- The game folder report showed Jedi from the Start's 18 areas in `files/modules` as `.rim` pairs (and the game's working copy `currentgame/end_m01aa.rim` matches the mod's area files), but the opening class choices still didn't show. Those choices are 6 new dialog.tlk lines; the Android game keeps dialog.tlk in its main OBB, and nothing shows it reads `override/dialog.tlk`.
- Patcher: `newLines` records the text of every line a mod appends or replaces. Before a GFF is written, `_inline` sets any LocString pointing at one of those lines to strref -1 with the text as English male and female strings. dialog.tlk still goes into override too.
- Not covered: 2DA cells that point at new lines (e.g. new base item names), and base-game files that use a replaced line the mod doesn't patch. Those need dialog.tlk itself, which would mean the patch OBB (ask first).

### Game areas, movies, lip-sync and dialog.tlk go into the patch OBB (Dec 18)
- With the `.rim` pair in `files/modules` and the dialog lines written into the dialogs, Trask still woke the player (Jedi from the Start). The user then said yes to changing the patch OBB, and the main OBB if needed, for this and future mods (originals kept for uninstall).
- `layout.dart`: `obbFolders` now also has `modules`, `movies` and `lips`, and `isObbKey('dialog.tlk')` is true. `ObbMods.sync` writes a `modules/<name>.mod` key as the `.rim` pair, other non-audio files as they are; only `stream*` files go through `AudioFix`.
- Installer: on Apply, copies of these keys that earlier builds put in the files folder (including the `.rim` pair and `override/dialog.tlk`) are deleted, restoring any backup.
- Next if the game still ignores them: the same files in the main OBB (approved), or check whether `modules/` in the patch OBB is read at all (the Area check in the folder report shows which copy the game loaded).

### Game areas, lip-sync and dialog.tlk go into the main OBB (Dec 18)
- Area check after the patch OBB build: `currentgame/end_m01aa.rim` (module.ifo, m01aa.are, m01aa.git) matched the game's own copy, though the patch OBB held the mod's `modules/end_m01aa.rim`. So the game loads areas only from the main OBB. The user approved main OBB changes.
- `lib/src/mods/main_obb_mods.dart`: the main OBB (1 GB+) is never copied. The app keeps its original file list (from the central directory to the end, a few MB) in `main_obb/<game>/original_list.bin`, then writes, at the old file list's offset, the mod files (stored) plus a new file list pointing the changed names at them (`ZipRebuilder.appendFiles`). Uninstall writes the kept list back at the same offset, which gives the original file byte for byte. A main OBB of a different size than the app wrote means a game update: the record is dropped.
- New file service calls (Shizuku AIDL ids 15 and 16, helper ops, MainActivity, `ShizukuBridge`): `readRange(path, offset, length, dest)` and `writeAt(path, offset, src)` (cut to offset, then append). SERVICE_VERSION 5, helper PROTOCOL 2.
- Routing: `isMainObbKey` (modules, lips, dialog.tlk) goes to `MainObbMods`; other OBB keys (stream audio, movies) go to the patch OBB.
- Folder report's Area check now lists every copy (files/modules, main OBB, patch OBB) that matches each loaded area file.
- Risk: the game or Play's downloader may check the main OBB's size. If the game refuses to start, Remove all mods puts it back.

### Main OBB keeps its exact size (Dec 18)
- After the append build, the game downloaded a fresh main OBB on start: it checks the main OBB's size (the patch OBB's size change was fine earlier).
- `ZipRebuilder.sameSizePlan`: mod files (stored) go into the space of the files they replace plus "spare" files (`spareInMainObb`: dialogde/es/fr/it.tlk and de/es/fr/it subtitle .txt, dropped from the file list), best fit, largest first. The new file list goes at the old one's offset; the zip comment pads to the old length, so the file size never changes.
- `MainObbMods`: keeps the original file list and every byte range it writes over (`main_obb/<game>/saved_<offset>.bin`), writes data first and the list last, and restores the list first and data after. It tells the app's own file from the game's by hashing the file list (sha1), so a fresh download from the game is taken as the original.
- File service: `writeAt` became `writeRange` (overwrite, never changes the size).
- `splitModule` no longer duplicates: main `.rim` = module.ifo, .are, .git; `_s.rim` = the rest (matches the game's working copy in currentgame).
- Assumes the game runs in English. Other languages' dialog files are unusable while mods are in.

### Areas without the main OBB (Dec 18)
- The same-size main OBB build still made the game download a fresh main OBB, so the game checks more than the size (likely the contents). The main OBB is no longer changed. `isMainObbKey` is always false; `MainObbMods.sync({})` runs on Apply only to put back a main OBB an older build changed.
- A `modules/<name>.mod` key is installed (installer.dart, `moduleParts`) as: `files/modules/<name>_s.rim` (everything but the area files), and for a game area, its `.are` and `.git` into override (named after the area, and override comes before module files). module.ifo is shared by every area, so the game's own stays. A new area goes in whole as `<name>.rim` + `<name>_s.rim`. The written files per key are kept in `installed/<game>.parts.json` (`ModuleFiles`) for removal and Check installed files. Older installs of the same key are put in again this way.
- dialog.tlk goes to override again (lines are also written into the files that use them). Lip-sync and movies go to the patch OBB with stream audio.
- Untested on the phone: whether override beats the main OBB for `.are`/`.git`. The Area check in the folder report now also says when a loaded area file matches the override copy.

### Areas test: whole area in files/modules (Dec 18)
- Area check after the override build: `m01aa.are`/`.git`/`module.ifo` still matched the main OBB, though the mod's (different) copies were in override. So override doesn't work for area files.
- Now each `modules/<name>.mod` key goes in as `files/modules/<name>.rim` (module.ifo, .are, .git), `<name>_s.rim` (the rest) and `<name>.mod` (the whole PC file), with no override copies (`moduleInstallKeys`). Earlier layouts are removed and put in again. The Area check also compares with the `.mod`.
- If the game still loads the main OBB copy, area files (.are/.git/.ifo) can't be changed on Android without the main OBB, which the game re-downloads when changed. Mods would then be limited to what lives in `_s.rim`, override and the patch OBB.

### Areas work as `.mod` in files/modules; !ReplaceFile fix (Dec 18)
- Area check: `files/currentgame/end_m01aa.mod` matched the `.mod` in `files/modules`, with the mod's own files. The game loads a PC-style `.mod` from files/modules. Areas now go in only as the `.mod` (`moduleInstallKeys` = the key itself); older layouts are removed on Apply.
- The first `.mod` builds probably worked too. Jedi from the Start still looked unchanged because of a patcher bug: in a module destination, `!ReplaceFile=1` kept the archive's copy instead of the mod's (26 such sections in JFTS, including the opening dialog m01aa_c01.dlg). Fixed in `_gffList`. Checked against the user's zip: the opening shows all class choices on one node, with the mod's scripts.
- The main OBB, override and `.rim` routes for area files are not needed. MainObbMods stays only to put back a main OBB an older build changed.

### PC textures, scripts and archives inside archives (Dec 18)
- `lib/src/patcher/formats/tpc.dart` (our own code): reads .tpc (DXT1, DXT5, grey/RGB/RGBA, mip levels, cube maps as six stacked faces, TXI text after the image) and writes uncompressed TGA. Rows keep file order and the TGA header says bottom-left origin. `Tga.unpackRle` turns run-length TGA into the plain type.
- `lib/src/mods/android_convert.dart`: runs on Apply for each enabled mod, over its loose files plus its installer output. .tpc -> .tga (+ .txi when the mod has none), the .tpc key is dropped (`SyncPlan.build(dropped:)`); a mod that has both keeps its .tga. RLE .tga unpacked. Loose .nss in a chosen folder (or one folder below it) with no .ncs and with main/StartingConditional get compiled (includes from the mod, then base/<game>/nss). Cache: `<app files>/android/<game>/` (tex/<sha1>.tga, ncs/<mod>/x.ncs).
- `lib/src/nwscript/compile_source.dart`: shared `compileWithIncludes` and `hasEntryPoint` (patcher CompileList uses it too).
- ModArchive.kt `openInner`: .zip/.7z/.rar inside a mod are opened into a folder of the same name (3 levels), the inner archive removed; one that fails stays.
- UI: mod page "Changes for the phone"; Apply result "Converted for the phone".
- Unproven on the phone: the TGA row order for converted textures (if a converted texture shows upside down, flip rows in `TpcImage.toTga`), TGA cube maps, and whether the phone could read .tpc itself. Models (.mdl/.mdx) are installed as they are.

### Downloads keep going in the background (Dec 18)
- `DownloadService.kt`: foreground service (type dataSync, permission FOREGROUND_SERVICE_DATA_SYNC) that runs `Downloader.download` then `ModArchive.importArchive`, one at a time. The notification shows size, total, speed and "n more waiting", with a Cancel button (`Downloader` checks a cancelled flag). Done and failed downloads get their own notification.
- MainActivity `downloadAndImport` (args url, name, meta) starts it and answers when it ends; `onDestroy` calls `DownloadService.detach()`, so a result with no screen left is saved in `files/finished-downloads.json`. `takeFinishedDownloads` hands those out once; `NexusDownloads.collectFinished` adds them on the next start (mods page `_load`). Meta = name, Nexus source, id of the mod it replaces.
- Android 13+ is asked for notifications the first time a download starts.
- Untested on the phone.

### RAR5, model check, Community Patch prep (Dec 18)
- RAR5: `com.sorrowblue.sevenzipjbinding:7-Zip-JBinding-4Android:16.02-2.03.1` (7-Zip 16.02, LGPL 2.1 + unRAR restriction). `ModArchive.with7zip` opens RAR5, and RAR4 that junrar fails on. ProGuard keeps `net.sf.sevenzipjbinding.**`. Untested on the phone; if the native library fails to load, the error says so on import.
- Game folder report "Model check": models loose in the OBBs (header of two), then five models across chitin.key read from their BZF with their .mdx. `FolderTest.describeModel` prints file header, the two routine numbers and the name, and says whether they match PC KOTOR 1 (4273776/4216096, from memory, not checked against a file here). If the phone's models match, PC model mods should load from override as they are.
- KOTOR 1 Community Patch: deadlystream.com is blocked from this sandbox, so its installer couldn't be run here. The user installs it on the phone (browser download, then Open with / Share to the app) and sends the installer log. K1CP 1.10 uses HoloPatcher; HoloPatcher's `!OverrideType` key is ignored by our patcher.
- Model check result on the phone (Dec 18): five sampled models match PC KOTOR 1 (header, routines 4273776/4216096, .mdx sizes). PC model mods go into override unchanged. The phone's texture packs are `swpc_tex_gui.erf`/`swpc_tex_tpa.erf` (PC packs), so the game may read .tpc itself; if converted textures show upside down, stop converting .tpc rather than flipping.
- Community Patch installed on the phone (94 modules, 619 override files, 36 sounds/voice lines in the patch OBB).

### Honest "to copy / to remove" counts and per-mod state (Dec 19)
- Apply saves what it converted to `<app files>/android/<game>/last.json` (`AndroidConvert.saveLast`); the mods page plan adds it (`loadLast`) the way Apply does. Before this, a mod with .tpc textures showed copies and removals that Apply then found nothing to do for.
- Each mod tile says "In the game", "In the game · changes wait for Apply", "Not in the game yet · Apply to install", "Runs its installer on Apply" or "Switched off · still in the game until you Apply".

### Menu line and patch OBB override files; less stutter (Dec 19)
- The user said the menu line doesn't show. Theory (not proven): the game uses the patch OBB's own `override/` files (71 .gui, 427 .tga, 6 .dlg) over a same-named file in files/override. The magenta clothes test passed because those textures aren't in the patch OBB.
- So `ObbMods.routeOverride` sends any enabled mod's override file whose name is in the patch OBB's override folder to the patch OBB (key `override/<name>`, `isObbKey` true). Names come from `ObbMods.overrideNames` (saved to obb_mods/<game>/override_names.json for the mod list).
- `MenuNote.prepare` builds the menu layouts with the line into `menu_note/out/` and the installer adds them to the patch OBB sync. Old files/override copies are removed. The menu picture mod (and_main_bg.tga) now goes the same way.
- Stutter: `lastOutputs` hashed every installer output (256 MB with the Community Patch) on the screen's thread on each refresh. Logs now keep size and sha1 (`fileInfo`); older logs are hashed in an isolate. TPC decoding runs in an isolate.
- Game folder report "Menu line check": menu_note record, menu entries in the OBB record, and for each patch OBB .gui named like main: has LBL_KMM_MODS?, every control's tag, type, extent, font, strref, text (Dec 19). Phone showed stock menu, no line, and a thin empty rounded outline at the left edge.
- User pointed at mainmenu.gui in the patch OBB. MenuNote now takes any .gui named mainmenu* as the main menu, and matches button tags loosely (NEWGAME/LOADGAME anywhere in the tag).
- Report showed LBL_KMM_MODS in patch OBB mainmenu.gui at 20,-783 512x1536: the template was the full-screen LBL_3DVIEW (fnt_console, 1024x768). `addLabel` now copies a small text label (not fnt_console, height <= 64), else a button; line height 20..40; fnt_console becomes dialogfont16x16; TOP kept on screen.
- The phone's menu shows Continue and Google Play, which patch OBB mainmenu.gui (1024x768; LOADGAME NEWGAME MOVIES OPTIONS EXIT WARP) doesn't have. The phone may use another layout or draw the menu natively. `MenuNote.prepare` now checks every patch OBB .gui; the report lists the buttons of every patch OBB layout.

### Mods dropping off the list (Dec 19)
- Cause: MainActivity was singleTop with taskAffinity "", so Open with / Share / nxm links from a browser started a second app copy (own Flutter engine, own ModStore). The older copy's next save wrote over the newer list.
- Fixes: launchMode singleTask (new links and files reach the running copy through onNewIntent). `ModStore.save` merges in mods another copy saved (list file stamp = size + mtime), never ones removed or replaced in this run, and only when their folder exists. `reloadIfChanged` runs when the app comes back to the front. `add` replaces an entry with the same id.
- `ModStore.recoverOrphans` (on start, after finished downloads): mod folders with files but no list entry, untouched for 15 minutes and without `.importing`, come back switched off; name from `info.json` (written by ModArchive.kt from now on), else the single top folder, else "Recovered mod".
- 7z with coders commons-compress can't read (BCJ2: "multi input/output stream coders not supported") falls back to 7-Zip (with7zip SEVEN_ZIP).

### Installer fixes from Taris Rapid Transit and Recruit HK-47 (Dec 19)
- `parseNumber`/`parseWhole` in patcher.dart: numbers with a comma decimal point (`6,12E-17`, from installers made on European-language PCs), spaces, and `5.0` for whole numbers.
- `_modBytes`: when a file isn't at root/dataPath/name or root/name, look under the installer's parent folder, nearest first; an .ini from anywhere, another file only when the mod has exactly one of that name. A missing option .ini error now names where it looked and the mod's .ini files.
- Script compile on the phone stopped at the game's nwscript.nss line 5145 "Unknown type INT" for every script. Parser `builtinType` now takes all-capital type names (INT, FLOAT...) as the built-in type. Compile errors now quote the line they stop at ("the line reads: ..."), so the next unknown construct in the game's nwscript.nss shows in the log.
- Recruit HK-47 on Taris v2.1 has an old namespaces.ini next to TSLPatcher.exe (options point at VanillaKebla.ini etc. that aren't there) and the real one in tslpatchdata. installerDirs now drops a namespaces.ini folder that has its own tslpatchdata installer folder (TSLPatcher reads only tslpatchdata/namespaces.ini).
- The game's nwscript.nss line 5145 is `void SetAvailableNPCId(INT nNPC, OBJECT_ID oidNPC);`. Parser `internalTypes` maps all-capital BioWare names (OBJECT_ID, INTEGER, BOOL, DWORD, ...) to the built-in type, so routine numbering stays intact.
- Community Patch log (2,188 lines, from the phone): one warning, `TLKList: "Replace0" isn't supported`. `[TLKList] Replace#=x.tlk` and `Append#=x.tlk` now go through `_tlkFile` like ReplaceFile#/AppendFile#; other unknown TLKList keys are logged with their value.
- CompileList: `Patcher.fillTokens` puts #2DAMEMORYn# and #StrRefn# (any case) into the script and the mod's own include files before compiling, as TSLPatcher does. Unset tokens stay and the compiler names the line. Phone log before this: 5 of 22 compiled, 17 stopped on such tokens.
- Game folder report "Shop check (Taris)": medpac templates (Cost, AddCost, BaseItem) from the base files, and every .utm in the Taris areas (files/modules .mod first, else OBB _s.rim) with name, tag, MarkUp, MarkDown, BuySellFlag, OnOpenStore. For the user's "medpacs sell for 50k at the first Taris shop" mod (Dec 19).
- Shop check now also lists, per Taris area with a store, the scripts that call OpenStore (routine number read from the game's nwscript.nss), their text constants and call arguments, and the dialog lines (EntryList/ReplyList Script/Active) that run them. If none, it lists the scripts run by dialogs named like the store. Purpose: the Larrim "medpac sells for 50k" mod. Store data (MarkUp/MarkDown) is kept in the save once an area is visited, so changing larrim.utm only helps new games; the plan is an override copy of the store-opening script that passes a big nBonusMarkDown to OpenStore (Dec 19).
- Fix (Dec 19): the Shop check read nwscript.nss as UTF-8 and silently failed ("OpenStore routine: not found"); it now reads it as Latin-1 and says why when it can't. Without the routine number it still lists the scripts run by dialogs named like each store, with the steps of short scripts (disassembly), so the Larrim mod can copy what the opener does.
