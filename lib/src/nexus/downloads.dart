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
    final archive = await bridge.downloadAndImport(links.first, file.fileName);
    final mod = modFromArchive(
      archive,
      name: nexusModName(info, file),
      nexus: NexusSource(modId: info.modId, fileId: file.fileId, version: file.version, fileName: file.fileName),
    );
    if (replacing != null) {
      mod.enabled = replacing.enabled && mod.installable;
      await store.replace(replacing, mod);
    } else {
      await store.add(mod);
    }
    return mod;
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
