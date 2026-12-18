# Plan: KOTOR Android mod manager

Written 2026-12-18. The longer version, with sources, is the owner's "KOTOR Android mod manager plan" doc.

## Findings

- **How mods load.** Both Aspyr ports read loose files from their own app folder. KOTOR 1: `Android/data/com.aspyr.swkotor/files/override`. KOTOR 2: `Android/data/com.aspyr.swkotorii/files/dlc/mods_<language>/`. Base data is packed in the OBB; changed OBBs are rejected and downloaded again.
- **Works on mobile:** retextures and models, items, creatures, dialogs and compiled scripts, 2DA tables once merged, mobile rebuilds such as MTSLRCM, KOTOR 2 music converted to the mobile audio format.
- **Risky or broken:** anything touching APK/OBB, PC music for KOTOR 1, voice replacement, some UI textures (different names on Android), very high-resolution packs, big module mods (K1R, Brotherhood of Shadow) on KOTOR 1. Whether KOTOR 1 reads a loose `dialog.tlk` is unconfirmed.
- **File access.** Android 11 blocked `Android/data`; Android 13 closed the folder-picker loophole. Shizuku (ADB rights via wireless debugging) works on 13 to 15; there are reports of trouble on some Android 16 Samsung phones. Root and copying from a PC always work.
- **Existing tools.** KOTORPatcher for Android (2017 to 2018, 2DA only, inactive). HoloPatcher/PyKotor (LGPL-3.0) reproduces TSLPatcher in Python, including a built-in script compiler.

## Design: staged rebuild

The app never edits the game folder piece by piece. It keeps the untouched base files (extracted once from the OBB) and every imported mod in its own storage, rebuilds the whole mod folder from the enabled mods in load order, replaying patcher installs on clean base files, and then copies only changed files into the game. Uninstall and reorder are just rebuilds, and 2DA merges never clobber each other.

## Stack

| Layer | Choice |
| --- | --- |
| UI and state | Flutter, Riverpod (from stage 2) |
| Mod database | SQLite via drift |
| Archives | Dart `archive` for zip; Kotlin with Commons Compress (7z) and junrar (rar) |
| File access | Kotlin: Shizuku user service; root and PC export as fallbacks |
| Patching | PyKotor's TSLPatcher engine running in Chaquopy |

## Stages

1. **Access test.** Reach, list and write the game folders through Shizuku; list the OBB. *(this build)*
2. **Loose-file manager.** Import zip, staged `override`, sync, uninstall by rebuild.
3. **Load order and conflicts.** Enable, disable, drag order; file conflict warnings; backups of the mod folder and saves; 7z and rar.
4. **Patcher installs.** Chaquopy + PyKotor; base 2DA and TLK from the OBB; `changes.ini` with install options; replay in order on every rebuild.
5. **KOTOR 2.** `dlc/mods_<language>` layout, language picker, MTSLRCM as the test case, music conversion if worth it.
6. **Polish.** Named mod builds, shareable logs, links to mod pages, compatibility list.

## Open questions

- Is the OBB a plain zip the app can read directly?
- Does KOTOR 1 read a loose `dialog.tlk` from `files`?
- Which path works for writes on the owner's phone, and does the game read files written that way?
