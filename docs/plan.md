# Plan: KOTOR Android mod manager

Written 2026-12-18. The longer version, with sources, is the owner's "KOTOR Android mod manager plan" doc.

## Findings

- **How mods load.** Both Aspyr ports read loose files from their own app folder. KOTOR 1: `Android/data/com.aspyr.swkotor/files/override`. KOTOR 2: `Android/data/com.aspyr.swkotorii/files/dlc/mods_<language>/`. Base data is packed in the OBB; changed OBBs are rejected and downloaded again.
- **Works on mobile:** retextures and models, items, creatures, dialogs and compiled scripts, 2DA tables once merged, mobile rebuilds such as MTSLRCM, KOTOR 2 music converted to the mobile audio format.
- **Risky or broken:** anything touching APK/OBB, PC music for KOTOR 1, voice replacement, some UI textures (different names on Android), very high-resolution packs, big module mods (K1R, Brotherhood of Shadow) on KOTOR 1. Whether KOTOR 1 reads a loose `dialog.tlk` is unconfirmed.
- **File access.** Android 11 blocked `Android/data`; Android 13 closed the folder-picker loophole. Shizuku (ADB rights via wireless debugging) works on 13 to 15; there are reports of trouble on some Android 16 Samsung phones. Root and copying from a PC always work.
- **Existing tools.** KOTORPatcher for Android (2017 to 2018, 2DA only, inactive). HoloPatcher/PyKotor (LGPL-3.0) reproduces TSLPatcher in Python. We don't use or read their code: our patcher is our own Dart code, written from the public file format descriptions.

## Design: staged rebuild

The app never edits the game folder piece by piece. It keeps the untouched base files (extracted once from the OBB) and every imported mod in its own storage, rebuilds the whole mod folder from the enabled mods in load order, replaying patcher installs on clean base files, and then copies only changed files into the game. Uninstall and reorder are just rebuilds, and 2DA merges never clobber each other.

## Stack

| Layer | Choice |
| --- | --- |
| UI and state | Flutter |
| Mod database | JSON files in app storage (`mods.json`, `profiles.json`, `installed/<game>.json`) |
| Archives | Kotlin: java.util.zip, Commons Compress (7z), junrar (RAR4) |
| File access | Kotlin: Shizuku user service; root and PC export as fallbacks |
| Patching | Our own Dart patcher (`lib/src/patcher/`), no third-party patcher code |

## Stages

1. **Access test.** *(done)* Shizuku reached KOTOR 1's folder on Android 16 and wrote a file.
2. **Loose-file manager.** *(done)* Import zip/7z/rar, enable, apply; the test mod loaded in game.
3. **Load order and conflicts.** *(done)* Drag order, conflict list, profiles, save backups, installed-file check.
4. **Game file formats.** Dart readers and writers for 2DA (binary V2.b and text), TLK, GFF, SSF and ERF/RIM/MOD. Round-trip tests built from samples made in code. Find the base 2DA/TLK files in the user's install (OBB or game folder).
5. **changes.ini patching.** namespaces.ini options; InstallList, 2DAList, TLKList, GFFList, SSFList, HACKList; 2DAMEMORY and StrRef tokens; replay every patcher in order on each apply; a log line per step. Mods with a CompileList are flagged until stage 6.
6. **NWScript compiler.** Our own `.nss` to `.ncs` compiler for CompileList, checked against PC-compiled scripts.
7. **KOTOR 2.** `dlc/mods_<language>` layout, language picker, MTSLRCM as the test case.
8. **Polish.** Shareable install logs, links to mod pages, compatibility list.

Rule for stages 4 to 6: no code from HoloPatcher, PyKotor, TSLPatcher, KOTORPatcher or any other patcher. Work only from format descriptions and from observed results. No game files in the repo.

## Open questions

- Is the OBB a plain zip the app can read directly?
- Does KOTOR 1 read a loose `dialog.tlk` from `files`?
- Where the Android port keeps its base 2DA and `dialog.tlk` (stage 4 finds out).
