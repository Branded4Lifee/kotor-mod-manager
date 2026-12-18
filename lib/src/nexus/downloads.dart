import 'dart:convert';

import '../mods/mod.dart';
import '../mods/mod_store.dart';
import '../shizuku_bridge.dart';
import 'nexus.dart';

/// Builds a mod from an extracted archive, the same way for every source.
Mod modFromArchive(ImportedArchive archive, {String? name, NexusSource? nexus}) {
  final mod = Mod(
    id: archive.id,
    name: name ?? archive.name,
    source: archive.source,
    addedAt: DateTime.now().millisecondsSinceEpoch,
    files: [for (final f in archive.files) ModFile.fromJson(f)],
    nexus: nexus,
  );
  mod.enabled = mod.installable;
  return mod;
}


/// Downloads a Nexus file and adds it to the mod list, or puts it in place
/// of an older version of the same mod.
class NexusDownloads {
  NexusDownloads(this.bridge, this.store, this.client);

  final ShizukuBridge bridge;
  final ModStore store;
  final NexusClient client;

  Future<Mod> download({
    required NexusModInfo info,
    required NexusFile file,
    String? key,
    int? expires,
    Mod? replacing,
  }) async {
    final links = await client.downloadLinks(info.modId, file.fileId, key: key, expires: expires);
    if (links.isEmpty) throw const NexusException('Nexus Mods gave no download address for this file.');
    final source = NexusSource(modId: info.modId, fileId: file.fileId, version: file.version, fileName: file.fileName);
    final meta = jsonEncode({
      'name': nexusModName(info, file),
      'nexus': source.toJson(),
      if (replacing != null) 'replacing': replacing.id,
    });
    final archive = await bridge.downloadAndImport(links.first, file.fileName, meta: meta);
    return addDownloaded(store, archive, meta);
  }

  /// Adds a downloaded archive with the details it was started with
  /// (name, Nexus file, mod it replaces).
  static Future<Mod> addDownloaded(ModStore store, ImportedArchive archive, String? meta) async {
    final m = meta == null ? const <String, dynamic>{} : jsonDecode(meta) as Map<String, dynamic>;
    final mod = modFromArchive(
      archive,
      name: m['name'] as String?,
      nexus: m['nexus'] is Map ? NexusSource.fromJson(Map<String, dynamic>.from(m['nexus'] as Map)) : null,
    );
    final replacing = store.mods.where((x) => x.id == m['replacing']).firstOrNull;
    if (replacing != null) {
      mod.enabled = replacing.enabled && mod.installable;
      await store.replace(replacing, mod);
    } else {
      await store.add(mod);
    }
    return mod;
  }

  /// Adds downloads that finished while the app was closed. Returns their names.
  static Future<List<String>> collectFinished(ShizukuBridge bridge, ModStore store) async {
    final names = <String>[];
    for (final f in await bridge.takeFinishedDownloads()) {
      names.add((await addDownloaded(store, f.archive, f.meta)).name);
    }
    return names;
  }
}

/// The mod's name, plus the file's own name when the page has several
/// different files (like an optional add-on).
String nexusModName(NexusModInfo info, NexusFile file) {
  final n = file.name.trim();
  if (n.isEmpty || n.toLowerCase() == info.name.toLowerCase() || n.toLowerCase().contains(info.name.toLowerCase())) {
    return n.isEmpty ? info.name : n;
  }
  return '${info.name}: $n';
}

/// The mod in the list that [fileId] is a newer version of, by the
/// author's "this file replaces that one" links, or null.
Mod? olderVersionOf(List<Mod> mods, NexusFileList list, int modId, int fileId) => mods
    .where((m) => m.nexus?.modId == modId && m.nexus!.fileId != fileId && list.newestFor(m.nexus!.fileId) == fileId)
    .firstOrNull;
