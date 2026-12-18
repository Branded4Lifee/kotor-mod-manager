import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The app's name and version as Nexus Mods asks every app to send them.
const appName = 'KOTOR Mod Manager';
const appVersion = '0.1.0';

/// KOTOR 1's name in Nexus Mods addresses (nexusmods.com/kotor).
const nexusGame = 'kotor';

/// A "Mod manager download" link: `nxm://kotor/mods/<mod>/files/<file>?key=..&expires=..`
class NxmLink {
  const NxmLink({required this.game, required this.modId, required this.fileId, this.key, this.expires, this.userId});

  /// Reads a link, or returns null when it isn't a Nexus mod file link.
  static NxmLink? parse(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'nxm') return null;
    final parts = [uri.host, ...uri.pathSegments].where((p) => p.isNotEmpty).toList();
    if (parts.length != 5 || parts[1] != 'mods' || parts[3] != 'files') return null;
    final modId = int.tryParse(parts[2]);
    final fileId = int.tryParse(parts[4]);
    if (modId == null || fileId == null) return null;
    final q = uri.queryParameters;
    return NxmLink(
      game: parts[0].toLowerCase(),
      modId: modId,
      fileId: fileId,
      key: q['key'],
      expires: int.tryParse(q['expires'] ?? ''),
      userId: int.tryParse(q['user_id'] ?? ''),
    );
  }

  final String game;
  final int modId;
  final int fileId;
  final String? key;
  final int? expires;
  final int? userId;

  bool get isKotor1 => game == nexusGame;

  /// Links from the website stop working after a while.
  bool expiredAt(DateTime now) => expires != null && now.millisecondsSinceEpoch ~/ 1000 > expires!;
}

/// Reads a Nexus mod id from a page address or a bare number:
/// `https://www.nexusmods.com/kotor/mods/1234?tab=files` or `1234`.
int? parseModRef(String text) {
  final t = text.trim();
  final n = int.tryParse(t);
  if (n != null) return n > 0 ? n : null;
  final uri = Uri.tryParse(t);
  if (uri == null || !uri.host.toLowerCase().endsWith('nexusmods.com')) return null;
  final seg = uri.pathSegments;
  final i = seg.indexOf('mods');
  if (i < 1 || i + 1 >= seg.length || seg[i - 1].toLowerCase() != nexusGame) return null;
  return int.tryParse(seg[i + 1]);
}

class NexusUser {
  const NexusUser({required this.name, required this.isPremium, required this.userId});

  factory NexusUser.fromJson(Map<String, dynamic> json) => NexusUser(
        name: (json['name'] as String?) ?? '',
        isPremium: json['is_premium'] == true || json['is_premium?'] == true,
        userId: (json['user_id'] as num?)?.toInt() ?? 0,
      );

  final String name;
  final bool isPremium;
  final int userId;

  Map<String, dynamic> toJson() => {'name': name, 'is_premium': isPremium, 'user_id': userId};
}

class NexusModInfo {
  const NexusModInfo({required this.modId, required this.name, required this.version, required this.author});

  factory NexusModInfo.fromJson(Map<String, dynamic> json) => NexusModInfo(
        modId: (json['mod_id'] as num?)?.toInt() ?? 0,
        name: (json['name'] as String?) ?? 'Mod',
        version: (json['version'] as String?) ?? '',
        author: (json['author'] as String?) ?? '',
      );

  final int modId;
  final String name;
  final String version;
  final String author;
}

class NexusFile {
  const NexusFile({
    required this.fileId,
    required this.name,
    required this.version,
    required this.fileName,
    required this.category,
    required this.sizeKb,
    required this.uploaded,
  });

  factory NexusFile.fromJson(Map<String, dynamic> json) => NexusFile(
        fileId: (json['file_id'] as num?)?.toInt() ?? (json['id'] as List?)?.first as int? ?? 0,
        name: (json['name'] as String?) ?? '',
        version: (json['version'] as String?) ?? (json['mod_version'] as String?) ?? '',
        fileName: (json['file_name'] as String?) ?? 'mod.zip',
        category: (json['category_name'] as String?) ?? '',
        sizeKb: (json['size_kb'] as num?)?.toInt() ?? (json['size'] as num?)?.toInt() ?? 0,
        uploaded: (json['uploaded_timestamp'] as num?)?.toInt() ?? 0,
      );

  final int fileId;
  final String name;
  final String version;
  final String fileName;

  /// MAIN, UPDATE, OPTIONAL, OLD_VERSION, MISCELLANEOUS, ARCHIVED.
  final String category;
  final int sizeKb;

  /// Seconds since the epoch.
  final int uploaded;

  bool get isCurrent => category != 'OLD_VERSION' && category != 'ARCHIVED' && category != 'DELETED';
}

/// A mod's files and the "this file replaces that one" links its author set.
class NexusFileList {
  const NexusFileList(this.files, this.updates);

  factory NexusFileList.fromJson(Map<String, dynamic> json) => NexusFileList(
        [for (final f in (json['files'] as List? ?? const [])) NexusFile.fromJson(Map<String, dynamic>.from(f as Map))],
        {
          for (final u in (json['file_updates'] as List? ?? const []))
            if (u is Map && u['old_file_id'] is num && u['new_file_id'] is num)
              (u['old_file_id'] as num).toInt(): (u['new_file_id'] as num).toInt(),
        },
      );

  final List<NexusFile> files;

  /// Old file id to the file id that replaced it.
  final Map<int, int> updates;

  NexusFile? byId(int id) => files.where((f) => f.fileId == id).firstOrNull;

  /// The files worth offering for download, main files first, newest first.
  List<NexusFile> get current {
    int rank(NexusFile f) => switch (f.category) { 'MAIN' => 0, 'UPDATE' => 1, 'OPTIONAL' => 2, _ => 3 };
    return files.where((f) => f.isCurrent).toList()
      ..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : b.uploaded - a.uploaded);
  }

  /// Follows the replace links from [fileId] to the newest file, or returns
  /// null when nothing replaced it.
  int? newestFor(int fileId) {
    var id = fileId;
    final seen = <int>{id};
    while (true) {
      final next = updates[id];
      if (next == null || !seen.add(next)) break;
      id = next;
    }
    return id == fileId ? null : id;
  }
}

/// What a mod's update check found.
class NexusUpdate {
  const NexusUpdate({required this.modId, this.newFile, this.note});

  final int modId;

  /// The newer file to download, when there is one.
  final NexusFile? newFile;

  /// Why the check couldn't say, or that the file was retired with no replacement.
  final String? note;
}

class NexusException implements Exception {
  const NexusException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

/// Talks to the Nexus Mods API with the user's own key. Every call here
/// runs only because the user pressed something.
class NexusClient {
  NexusClient(this.apiKey, {HttpClient Function()? http}) : _http = http ?? HttpClient.new;

  static const base = 'https://api.nexusmods.com/v1';

  final String apiKey;
  final HttpClient Function() _http;

  Future<NexusUser> validate() async => NexusUser.fromJson(await _get('/users/validate.json') as Map<String, dynamic>);

  Future<NexusModInfo> mod(int modId) async =>
      NexusModInfo.fromJson(await _get('/games/$nexusGame/mods/$modId.json') as Map<String, dynamic>);

  Future<NexusFileList> files(int modId) async =>
      NexusFileList.fromJson(await _get('/games/$nexusGame/mods/$modId/files.json') as Map<String, dynamic>);

  /// Download addresses for a file. Free accounts need the key and expiry
  /// from a "Mod manager download" link; Premium accounts don't.
  Future<List<String>> downloadLinks(int modId, int fileId, {String? key, int? expires}) async {
    final query = key == null ? '' : '?key=${Uri.encodeQueryComponent(key)}&expires=$expires';
    final json = await _get('/games/$nexusGame/mods/$modId/files/$fileId/download_link.json$query');
    return [
      for (final e in (json as List))
        if (e is Map && e['URI'] is String && (e['URI'] as String).startsWith('https://')) e['URI'] as String,
    ];
  }

  /// Checks one mod that came from Nexus for a newer file.
  Future<NexusUpdate> checkUpdate(int modId, int fileId) async {
    final list = await files(modId);
    final newest = list.newestFor(fileId);
    if (newest != null) {
      final f = list.byId(newest);
      if (f != null) return NexusUpdate(modId: modId, newFile: f);
    }
    final mine = list.byId(fileId);
    if (mine != null && !mine.isCurrent) {
      final main = list.current.where((f) => f.category == 'MAIN').firstOrNull;
      if (main != null && main.uploaded > mine.uploaded) return NexusUpdate(modId: modId, newFile: main);
      return NexusUpdate(modId: modId, note: 'The author retired this file.');
    }
    return NexusUpdate(modId: modId);
  }

  Future<Object?> _get(String path) async {
    final client = _http();
    try {
      final request = await client.getUrl(Uri.parse('$base$path')).timeout(const Duration(seconds: 20));
      request.headers
        ..set('apikey', apiKey)
        ..set('Application-Name', appName)
        ..set('Application-Version', appVersion)
        ..set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(const Duration(seconds: 30));
      final body = await response.transform(utf8.decoder).join();
      switch (response.statusCode) {
        case >= 200 && < 300:
          return jsonDecode(body);
        case 401:
          throw const NexusException('Nexus Mods didn\'t accept the API key. Paste it again from your Nexus account.',
              status: 401);
        case 403:
          throw const NexusException(
              'Nexus Mods only allows this download with Premium. Use "Mod manager download" on the mod\'s Files page instead.',
              status: 403);
        case 404:
          throw const NexusException('Nexus Mods couldn\'t find that mod or file.', status: 404);
        case 429:
          throw const NexusException('Nexus Mods says too many requests were made today. Try again later.',
              status: 429);
        default:
          throw NexusException('Nexus Mods answered with an error (${response.statusCode}).',
              status: response.statusCode);
      }
    } on SocketException {
      throw const NexusException('Couldn\'t reach Nexus Mods. Check your internet connection.');
    } on TimeoutException {
      throw const NexusException('Nexus Mods took too long to answer. Try again.');
    } finally {
      client.close();
    }
  }
}

/// Keeps the API key and the signed-in name in app storage that isn't
/// copied to cloud backups.
class NexusAccount {
  NexusAccount(this.dir);

  final String dir;

  File get _file => File('$dir/nexus.json');

  String? apiKey;
  NexusUser? user;

  bool get signedIn => apiKey != null && user != null;

  NexusClient? get client => apiKey == null ? null : NexusClient(apiKey!);

  Future<void> load() async {
    try {
      if (!await _file.exists()) return;
      final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      apiKey = json['apiKey'] as String?;
      user = json['user'] is Map ? NexusUser.fromJson(Map<String, dynamic>.from(json['user'] as Map)) : null;
    } catch (_) {
      apiKey = null;
      user = null;
    }
  }

  /// Checks the key with Nexus, then keeps it.
  Future<NexusUser> signIn(String key, {NexusClient? client}) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) throw const NexusException('Paste your API key first.');
    final u = await (client ?? NexusClient(trimmed)).validate();
    apiKey = trimmed;
    user = u;
    await Directory(dir).create(recursive: true);
    await _file.writeAsString(jsonEncode({'apiKey': trimmed, 'user': u.toJson()}), flush: true);
    return u;
  }

  /// Checks the saved key again, which also picks up a Premium change.
  Future<NexusUser> refresh() async {
    final key = apiKey;
    if (key == null) throw const NexusException('Not signed in.');
    return signIn(key);
  }

  Future<void> signOut() async {
    apiKey = null;
    user = null;
    if (await _file.exists()) await _file.delete();
  }
}
