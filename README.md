# KOTOR Mod Manager

An on-device mod manager for the Aspyr Android ports of *Star Wars: Knights of the Old Republic* (KOTOR 1) and *The Sith Lords* (KOTOR 2). The goal is to install, order and remove PC mods, including TSLPatcher installers, straight from the phone.

**Current stage: 1, access test.** This build only checks that the app can reach each game's folder through Shizuku. It doesn't install mods yet.

## Install the test build

1. On your phone, open the repo's **Releases** page and download `kotor-mod-manager.apk` from **Latest test build**.
2. Open the file and allow installs from your browser or file manager when Android asks.

Every push to `main` rebuilds the APK. The build is also attached to each run on the **Actions** tab.

## Set up Shizuku

Android 11 and later block apps from other apps' `Android/data` folders. Shizuku gives this app the same access a PC gets over ADB, without root.

1. Install **Shizuku** from the Play Store.
2. Turn on **Developer options** (Settings > About phone > tap Build number 7 times), then turn on **Wireless debugging**.
3. In Shizuku, choose **Start via Wireless debugging** and pair it using the notification it shows.
4. Open KOTOR Mod Manager and tap **Allow Shizuku access**.

Shizuku stops when the phone restarts. Start it again from the Shizuku app before using this one.

## Run the access test

Open each game at least once first, so Android creates its folders. Then tap **Run test** next to KOTOR 1 or KOTOR 2. The test:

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
