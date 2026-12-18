import '../patcher/patch_runner.dart';
import 'mod.dart';

/// A file the app put into the game's mod folder.
class InstalledFile {
  const InstalledFile({
    required this.modId,
    required this.sha1,
    required this.size,
    this.backedUp = false,
  });

  factory InstalledFile.fromJson(Map<String, dynamic> json) => InstalledFile(
        modId: json['modId'] as String,
        sha1: json['sha1'] as String,
        size: (json['size'] as num).toInt(),
        backedUp: json['backedUp'] == true,
      );

  final String modId;
  final String sha1;
  final int size;

  /// True when a file of the same name was already in the game folder and
  /// the app saved a copy before replacing it. Uninstalling puts it back.
  final bool backedUp;

  InstalledFile copyWith({String? modId, String? sha1, int? size}) => InstalledFile(
        modId: modId ?? this.modId,
        sha1: sha1 ?? this.sha1,
        size: size ?? this.size,
        backedUp: backedUp,
      );

  Map<String, dynamic> toJson() => {'modId': modId, 'sha1': sha1, 'size': size, 'backedUp': backedUp};
}

/// A file that should be in the game folder, and the mod it comes from.
class WantedFile {
  const WantedFile(this.name, this.mod, this.file, {this.source});

  /// Where the file goes: a lower-case name for override, or a path such
  /// as `modules/x.mod` under the game's files folder.
  final String name;
  final Mod mod;
  final ModFile file;

  /// Where the file is in app storage when an installer made it; null for
  /// a file straight from the mod's archive.
  final String? source;
}

/// The difference between the enabled mods and what's in the game folder.
class SyncPlan {
  SyncPlan._(this.wanted, this.copies, this.deletes, this.conflicts);

  /// Works out what to copy and delete. [mods] is the load order: when two
  /// enabled mods have a file with the same name, the later mod wins.
  ///
  /// [patched] holds installer output by mod id. It comes after that mod's
  /// loose files, so it wins over them. [dropped] holds install keys, by
  /// mod id, that are left out (such as a .tpc texture converted to .tga).
  factory SyncPlan.build(List<Mod> mods, Map<String, InstalledFile> installed,
      {Map<String, List<PatchedFile>> patched = const {}, Map<String, Set<String>> dropped = const {}}) {
    final wanted = <String, WantedFile>{};
    final providers = <String, List<Mod>>{};
    for (final mod in mods) {
      if (!mod.enabled || !mod.installable) continue;
      final skip = dropped[mod.id] ?? const <String>{};
      mod.installFiles.forEach((name, file) {
        if (skip.contains(name)) return;
        wanted[name] = WantedFile(name, mod, file);
        providers.putIfAbsent(name, () => []).add(mod);
      });
      for (final p in patched[mod.id] ?? const <PatchedFile>[]) {
        if (skip.contains(p.name)) continue;
        wanted[p.name] = WantedFile(p.name, mod, ModFile(p.name, p.size, p.sha1), source: p.path);
        final list = providers.putIfAbsent(p.name, () => []);
        if (list.isEmpty || list.last.id != mod.id) list.add(mod);
      }
    }
    final copies = <WantedFile>[
      for (final w in wanted.values)
        if (installed[w.name] case final have
            when have == null || have.sha1 != w.file.sha1 || have.modId != w.mod.id)
          w,
    ]..sort((a, b) => a.name.compareTo(b.name));
    final deletes = [
      for (final name in installed.keys)
        if (!wanted.containsKey(name)) name,
    ]..sort();
    providers.removeWhere((_, mods) => mods.length < 2);
    return SyncPlan._(wanted, copies, deletes, providers);
  }

  /// Every file that should be in the game folder, by lowercase name.
  final Map<String, WantedFile> wanted;

  /// Files to copy into the game: new, changed, or now from another mod.
  final List<WantedFile> copies;

  /// Files the app installed earlier that no enabled mod provides any more.
  final List<String> deletes;

  /// File names that more than one enabled mod provides, with those mods in
  /// load order. The last one wins.
  final Map<String, List<Mod>> conflicts;

  /// Files from [mod] that a later mod replaces, with the winning mod.
  Map<String, Mod> lostBy(Mod mod) => {
        for (final e in conflicts.entries)
          if (e.value.any((m) => m.id == mod.id) && e.value.last.id != mod.id) e.key: e.value.last,
      };

  /// Files where [mod] wins over earlier mods, with the mods it beats.
  Map<String, List<Mod>> wonBy(Mod mod) => {
        for (final e in conflicts.entries)
          if (e.value.last.id == mod.id) e.key: e.value.sublist(0, e.value.length - 1),
      };

  bool get isEmpty => copies.isEmpty && deletes.isEmpty;

  /// Install records whose file went missing from the game are marked with
  /// this hash so the next apply copies them again.
  static const missing = '';
}
