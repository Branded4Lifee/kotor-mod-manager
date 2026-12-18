# Handoff

Read this first when picking up the work. Keep it current: update it in the same push as the code it describes.

## Status (2026-12-18)

- **Stage 2, loose-file manager for KOTOR 1: written 2026-12-18, needs a run on the phone.** Import .zip/.7z/.rar, enable, order, apply, uninstall with backups of replaced files. 13 unit tests pass and `flutter analyze` is clean locally.
- **Next on the phone:** import `test-mods/kmm-test-magenta-clothes.zip` (12 Basic Clothing TGAs, `p{f,m}bb{s,m,l}{01,02}`, 512x512 24-bit), apply, and check in game that it loads. Key unknown: whether the game reads files that the shell user (Shizuku) wrote into `override`.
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

## Next

- Stage 2 follow-ups after the phone test: movies/modules folders if the port reads them, a real database (drift) if mods.json gets slow, drag-to-reorder.
- Stage 3: conflict view per file, saved profiles, a full backup of `override` before the first apply.
- Stage 4: TSLPatcher installs with PyKotor in Chaquopy (see `docs/plan.md`). Needs clean base 2DA/TLK from the user's own install.

## Build notes

- Maven Central sometimes answers 429 (too many requests) during the Gradle download step. Rerunning the job fixes it.
