# KOTOR Mod Manager

An on-device mod manager for the Aspyr Android ports of *Star Wars: Knights of the Old Republic* (KOTOR 1) and *The Sith Lords* (KOTOR 2). The goal is to install, order and remove PC mods, including TSLPatcher installers, straight from the phone.

**Current stage: 3, loose-file mods for KOTOR 1 with load order, conflicts, profiles and save backups.** Import a downloaded `.zip`, `.7z` or `.rar` (RAR 4), turn mods on or off, drag to set the load order and apply. Installer mods (TSLPatcher/HoloPatcher) and KOTOR 2 come in later stages. Needs Android 8 or later.

## Install the test build

1. On your phone, open the repo's **Releases** page and download `kotor-mod-manager.apk` from **Latest test build**.
2. Open the file and allow installs from your browser or file manager when Android asks.

Every push to `main` rebuilds the APK. The build is also attached to each run on the **Actions** tab.

## Set up Shizuku

Android 11 and later block apps from other apps' `Android/data` folders. Shizuku gives this app the same access a PC gets over ADB, without root.

1. Install **Shizuku** from the Play Store.
2. Turn on **Developer options** (Settings > About phone > tap Build number 7 times), then turn on **Wireless debugging**.
3. In Shizuku, choose **Start via Wireless debugging** and pair it using the notification it shows.
4. Open KOTOR Mod Manager. It asks for Shizuku permission the first time you apply mods.

Shizuku stops when the phone restarts. Start it again from the Shizuku app before using this one.

## Install mods

1. Download a mod on your phone. Loose-file mods (ones whose readme says to copy files into `Override`) work now.
2. Tap **Import mod** and pick the archive. The app unpacks it into its own storage.
3. If the mod has options (folders with the same file names), open it and tick the folders you want.
4. Turn mods on or off and drag the handles to set the load order. When two mods have the same file, the one lower in the list wins. **Conflicts** in the menu lists every shared file and its winner; each mod's page shows its own.
5. Tap **Apply to game**. The app copies only what changed into `override`.

To uninstall, turn a mod off (or delete it) and tap **Apply to game** again. The app only removes files it put there. If a file with the same name was already in `override`, it saves a copy before replacing it and puts it back when the mod is removed. **Remove all mods from the game** in the menu turns everything off in one go.

### More in the menu

- **Profiles:** save the current setup (mods on, order, options) under a name and switch back to it later. Switching changes the list; tap **Apply to game** to install it.
- **Save backups:** copy the game's `saves` folder into the app, and restore it later. Backups are lost if you uninstall the app.
- **Check installed files:** finds mod files that went missing (for example after a game update) so the next apply puts them back, and files changed outside the app, which it leaves alone.

### Test mod

`test-mods/kmm-test-magenta-clothes.zip` turns the Basic Clothing outfit into a pink and green checker that says MOD OK. It's made from scratch and holds no game files. Import it, apply, then wear Basic Clothing in KOTOR 1 (a new game has some in the footlocker in the first room).

## Run the access test

The access test is in the top-right menu. Open each game at least once first, so Android creates its folders. Then tap **Run test** next to KOTOR 1 or KOTOR 2. The test:

- opens the game's `Android/data/<package>/files` folder and lists it,
- checks for the mod folder (`override` for KOTOR 1, `dlc` for KOTOR 2),
- writes one small file, `kmm_access_test.txt`, reads it back and deletes it,
- lists the game's OBB folder.

Tap **Copy** on the report and paste it into the chat so the next stage can be built around what your phone allows.

## Where the games keep mods

| Game | Package | Mod folder |
| --- | --- | --- |
| KOTOR 1 | `com.aspyr.swkotor` | `Android/data/com.aspyr.swkotor/files/override` |
| KOTOR 2 | `com.aspyr.swkotorii` (older guides: `com.aspyr.swkotor2`) | `Android/data/com.aspyr.swkotorii/files/dlc/mods_<language>/` |

Never edit the APK or OBB: the game rejects changed OBBs and downloads them again.

## Build it yourself

Needs Flutter 3.50 or later (stable), Java 17 and Android SDK 36.

```
flutter pub get
flutter test
flutter build apk --release
```

See [HANDOFF.md](HANDOFF.md) for how the code is laid out and what comes next, and [docs/plan.md](docs/plan.md) for the full plan.


## Third-party code

- [libadb-android](https://github.com/MuntashirAkon/libadb-android), used under the Apache License 2.0 option of its dual licence, for built-in Wireless debugging.
- Conscrypt (Apache 2.0) and Bouncy Castle (MIT) for its TLS and certificates.
- Shizuku API (Apache 2.0), commons-compress (Apache 2.0), XZ for Java (public domain), junrar (UnRAR licence).
