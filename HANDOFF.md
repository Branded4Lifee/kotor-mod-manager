# Handoff

Read this first when picking up the work. Keep it current: update it in the same push as the code it describes.

## Status (2026-12-18)

- **Stage 1, access test: built (APK published 2026-12-18), waiting for a run on a real phone.** The repo is public so GitHub Actions builds are free. Build setup matches the Flutter 3.50 template: Gradle 9.5, AGP 9.3.1, Kotlin 2.4.20, Java 17.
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
- Release builds use R8; `android/app/proguard-rules.pro` keeps `FileService` and the AIDL classes, since Shizuku loads them by name.

## File map

| Path | What it is |
| --- | --- |
| `lib/main.dart` | App entry and theme |
| `lib/src/home_page.dart` | Stage 1 screen: Shizuku status, game cards, report |
| `lib/src/access_test.dart` | The access test steps and result summary |
| `lib/src/shizuku_bridge.dart` | Dart side of the method channel |
| `lib/src/games.dart` | Game packages, folders, path helpers |
| `android/app/src/main/aidl/.../IFileService.aidl` | Interface of the Shizuku file service |
| `android/app/src/main/kotlin/.../FileService.kt` | File operations run with Shizuku rights |
| `android/app/src/main/kotlin/.../MainActivity.kt` | Channel handler, permission and service binding |
| `android/app/src/main/AndroidManifest.xml` | Shizuku provider, package visibility queries |
| `.github/workflows/build.yml` | Analyze, test, build APK, publish prerelease |
| `test/games_test.dart` | Unit tests for paths and result summary |
| `docs/plan.md` | The full staged plan and research findings |

## Things to watch

- **Which path to write through.** The test tries `/storage/emulated/0/...` first, then `/data/media/0/...`. Writes for real installs should go through `/storage/emulated/0`: files written via `/data/media/0` may be owned by the shell user and the game might not read them. Confirm with the first report.
- **KOTOR 2 package name.** Play Store and OBB use `com.aspyr.swkotorii`; older guides say `com.aspyr.swkotor2`. The app checks both.
- **Signing.** CI signs with a cached debug key so builds install over each other. If the cache expires (7 days unused), the next build needs an uninstall first. Add a real release key as a repo secret before any public release.
- **Shizuku on Android 16.** There is an open report of Shizuku-enabled file managers failing on Samsung Fold 7. Root and a PC copy are the fallbacks in the plan.

## Next: stage 2, loose-file manager

Start once the stage 1 report shows read and write work.

1. Import a `.zip` through the Android file picker into app storage (`mods/<id>/`), with a manifest of its files.
2. Classify the mod: loose files, TSLPatcher installer (`tslpatchdata/changes.ini`), or a mobile-ready folder.
3. For loose-file mods, build a staged `override` in app storage from all enabled mods in order, with lowercase names.
4. Sync the staged folder into the game through `FileService`: add a `copyFromApp(src, dest)` call that streams through a `ParcelFileDescriptor`, and only copy changed files (hash cache).
5. Uninstall = rebuild without the mod, then sync deletions. Record which files the app owns so it never deletes files it didn't put there.
6. Persist the mod list (drift/SQLite) and add Riverpod when state grows.

Stage 3 (load order, conflicts, backups) and stage 4 (TSLPatcher installs via PyKotor in Chaquopy) are described in `docs/plan.md`.

## Build notes

- Maven Central sometimes answers 429 (too many requests) during the Gradle download step. Rerunning the job fixes it.
