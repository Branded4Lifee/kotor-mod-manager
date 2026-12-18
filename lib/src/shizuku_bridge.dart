import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

/// Shizuku's state as the Android side reports it.
class ShizukuStatus {
  const ShizukuStatus(this.raw);

  final Map<String, dynamic> raw;

  bool get shizukuInstalled => raw['shizukuInstalled'] == true;
  bool get running => raw['running'] == true;
  bool get preV11 => raw['preV11'] == true;
  bool get granted => raw['granted'] == true;
  bool get serviceBound => raw['serviceBound'] == true;
  int get version => (raw['version'] as int?) ?? -1;
  int get serverUid => (raw['serverUid'] as int?) ?? -1;
  int get sdkInt => (raw['sdkInt'] as int?) ?? 0;
  String get androidVersion => (raw['androidVersion'] as String?) ?? '?';
  String get device => (raw['device'] as String?) ?? '?';

  /// The app's own helper, started through Wireless debugging, is running.
  bool get helperRunning => raw['helperRunning'] == true;

  /// The app has paired with Wireless debugging at least once.
  bool get adbPaired => raw['adbPaired'] == true;

  /// Wireless debugging is switched on (Android 11+).
  bool get wirelessDebugging => raw['wirelessDebugging'] == true;

  /// Game files can be reached right now, through the helper or Shizuku.
  bool get ready => helperRunning || (running && granted);

  /// Shizuku runs as root (uid 0) or through ADB (uid 2000).
  String get mode => switch (serverUid) {
        0 => 'root',
        2000 => 'ADB / wireless debugging',
        -1 => 'unknown',
        _ => 'uid $serverUid',
      };
}

/// One file or folder from [ShizukuBridge.list].
class FsEntry {
  const FsEntry(this.name, this.isDir, this.size);

  final String name;
  final bool isDir;
  final int size;
}

/// A file call that the service ran but that failed, e.g. "Not found".
class FsException implements Exception {
  const FsException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Something another app handed over: a Nexus "Mod manager download" link,
/// or an archive opened or shared with this app.
class Incoming {
  const Incoming.nxm(String this.url) : uri = null;
  const Incoming.file(String this.uri) : url = null;

  final String? url;
  final String? uri;
}

/// What [ShizukuBridge.importArchive] extracted.
class ImportedArchive {
  const ImportedArchive(this.raw);

  final Map<String, dynamic> raw;

  String get id => raw['id'] as String;
  String get name => raw['name'] as String;
  String get source => raw['source'] as String;
  List<Map<String, dynamic>> get files =>
      [for (final f in raw['files'] as List) Map<String, dynamic>.from(f as Map)];
}

/// Talks to MainActivity.kt over the `kmm/shizuku` channel.
class ShizukuBridge {
  static const _channel = MethodChannel('kmm/shizuku');

  Future<ShizukuStatus> status() async {
    final raw = await _channel.invokeMapMethod<String, dynamic>('status');
    return ShizukuStatus(raw ?? const {});
  }

  /// Shows Shizuku's permission prompt. Returns false if the user said no,
  /// or chose "deny and don't ask again".
  Future<bool> requestPermission() async =>
      (await _channel.invokeMethod<bool>('requestPermission')) ?? false;

  /// Connects to Wireless debugging and starts the app's own helper.
  /// Returns a line for the user; throws [PlatformException] with the reason.
  Future<String> helperStart() async => (await _channel.invokeMethod<String>('helperStart')) ?? '';

  /// Stops the app's own helper.
  Future<void> helperStop() => _channel.invokeMethod('helperStop');

  /// Shows the pairing notification. Returns false when notifications are
  /// turned off for the app, so the code box can't show.
  Future<bool> pairStart() async => (await _channel.invokeMethod<bool>('pairStart')) ?? false;

  /// Pairs with the port and 6-digit code shown on the pairing screen.
  Future<void> pairManual(int port, String code) => _channel.invokeMethod('pairManual', {'port': port, 'code': code});

  /// Opens Developer options (or About phone when they're hidden).
  Future<bool> openDeveloperOptions() async => (await _channel.invokeMethod<bool>('openDeveloperOptions')) ?? false;

  /// Starts the file service and returns the uid it runs as.
  Future<int> bind() async => (await _channel.invokeMethod<int>('bind')) ?? -1;

  /// Version name of each installed package, or null when it isn't installed.
  Future<Map<String, String?>> packages(List<String> names) async {
    final raw = await _channel.invokeMapMethod<String, String?>('packages', {'names': names});
    return raw ?? const {};
  }

  /// Where an installed app's APK files and native libraries are, or null.
  Future<({String apk, List<String> splits, String libDir})?> apkInfo(String name) async {
    final raw = await _channel.invokeMapMethod<String, dynamic>('apkInfo', {'name': name});
    if (raw == null) return null;
    return (
      apk: raw['sourceDir'] as String,
      splits: [for (final s in (raw['splitSourceDirs'] as List? ?? const [])) '$s'],
      libDir: (raw['nativeLibraryDir'] as String?) ?? '',
    );
  }

  Future<List<FsEntry>> list(String path) async {
    final out = await _fs('list', {'path': path});
    return (out['entries'] as List)
        .cast<Map<String, dynamic>>()
        .map((e) => FsEntry(e['name'] as String, e['dir'] as bool, (e['size'] as num).toInt()))
        .toList();
  }

  Future<Map<String, dynamic>> stat(String path) => _fs('stat', {'path': path});

  Future<bool> mkdirs(String path) async => (await _fs('mkdirs', {'path': path}))['exists'] == true;

  Future<void> writeText(String path, String text) => _fs('writeText', {'path': path, 'text': text});

  Future<String> readText(String path) async => (await _fs('readText', {'path': path}))['text'] as String;

  Future<bool> delete(String path) async => (await _fs('delete', {'path': path}))['deleted'] == true;

  /// Copies a file from the app's own storage to [dest], e.g. into the
  /// game's override folder. Replaces any file already there.
  Future<void> copyIn(String dest, String src) => _fs('copyIn', {'dest': dest, 'src': src});

  /// Copies [src], e.g. a game file, to [dest] in the app's own storage.
  Future<void> copyOut(String src, String dest) => _fs('copyOut', {'src': src, 'dest': dest});

  /// Copies [length] bytes of [path] from [offset] into the app file [dest].
  Future<void> readRange(String path, int offset, int length, String dest) =>
      _fs('readRange', {'path': path, 'offset': offset, 'length': length, 'dest': dest});

  /// Writes the app file [src] over [path]'s bytes from [offset], never
  /// changing [path]'s size.
  Future<void> writeRange(String path, int offset, String src) =>
      _fs('writeRange', {'path': path, 'offset': offset, 'src': src});

  /// The first [count] bytes of a file as hex, and its size.
  Future<({String hex, int size})> head(String path, {int count = 16}) async {
    final out = await _fs('head', {'path': path, 'count': count});
    return (hex: out['hex'] as String, size: (out['size'] as num).toInt());
  }

  /// Files inside a zip (such as the game's OBB): name and size.
  Future<List<({String name, int size})>> zipList(String path) async {
    final out = await _fs('zipList', {'path': path});
    return [
      for (final e in (out['entries'] as List).cast<Map<String, dynamic>>())
        (name: e['name'] as String, size: (e['size'] as num).toInt()),
    ];
  }

  /// Extracts one entry of a zip the service can read into [dest] in app storage.
  Future<void> zipExtract(String zip, String entry, String dest) =>
      _fs('zipExtract', {'zip': zip, 'entry': entry, 'dest': dest});

  /// Opens Android's share sheet with [text], so it can be sent to any app.
  Future<void> shareText(String text, String subject) =>
      _channel.invokeMethod('shareText', {'text': text, 'subject': subject});

  /// The app's private files folder.
  /// Starts the game. False when it couldn't be started.
  Future<bool> launchGame(String package) async =>
      (await _channel.invokeMethod<bool>('launchGame', {'package': package})) ?? false;

  Future<String> appDir() async => (await _channel.invokeMethod<String>('appDir'))!;

  /// App storage that is never copied to cloud backups. The Nexus key lives here.
  Future<String> privateDir() async => (await _channel.invokeMethod<String>('privateDir'))!;

  /// Opens an https page in the browser.
  Future<bool> openUrl(String url) async => (await _channel.invokeMethod<bool>('openUrl', {'url': url})) ?? false;

  /// A Nexus link or an archive that another app sent, or null. Each is handed out once.
  Future<Incoming?> takeIncoming() async {
    final raw = await _channel.invokeMapMethod<String, String>('takeIncoming');
    if (raw == null) return null;
    return raw['kind'] == 'nxm' ? Incoming.nxm(raw['url']!) : Incoming.file(raw['uri']!);
  }

  /// Extracts an archive another app opened or shared with this one.
  Future<ImportedArchive> importUri(String uri) async =>
      ImportedArchive((await _channel.invokeMapMethod<String, dynamic>('importUri', {'uri': uri}))!);

  /// Downloads an archive over https in the background service (with a
  /// progress notification), then extracts it like [importArchive]. [meta]
  /// is kept with the result in case the app's screen closes first; see
  /// [takeFinishedDownloads].
  Future<ImportedArchive> downloadAndImport(String url, String name, {String? meta}) async => ImportedArchive(
      (await _channel.invokeMapMethod<String, dynamic>('downloadAndImport', {'url': url, 'name': name, 'meta': meta}))!);

  /// Downloads that finished while the app's screen was closed, each with
  /// the meta text it was started with. Each is handed out once.
  Future<List<({String? meta, ImportedArchive archive})>> takeFinishedDownloads() async {
    final text = await _channel.invokeMethod<String>('takeFinishedDownloads') ?? '[]';
    return [
      for (final e in (jsonDecode(text) as List).cast<Map<String, dynamic>>())
        (meta: e['meta'] as String?, archive: ImportedArchive(Map<String, dynamic>.from(e['archive'] as Map))),
    ];
  }

  /// Download progress as (bytes done, bytes in all; 0 when unknown).
  static final downloadProgress = StreamController<(int, int)>.broadcast();

  /// Calls from the Android side: a new link or file arrived, or download progress.
  static void listen({void Function()? onIncoming}) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'incoming':
          onIncoming?.call();
        case 'downloadProgress':
          final args = Map<String, dynamic>.from(call.arguments as Map);
          downloadProgress.add(((args['done'] as num).toInt(), (args['total'] as num).toInt()));
      }
      return null;
    });
  }

  /// Opens the system file picker, then extracts the chosen .zip, .7z or
  /// .rar into `mods/<id>/files/` in app storage. Returns null when the user
  /// backs out.
  Future<ImportedArchive?> importArchive() async {
    final raw = await _channel.invokeMapMethod<String, dynamic>('importArchive');
    return raw == null ? null : ImportedArchive(raw);
  }

  Future<Map<String, dynamic>> _fs(String method, Map<String, Object> args) async {
    final json = await _channel.invokeMethod<String>(method, args);
    final out = jsonDecode(json ?? '{}') as Map<String, dynamic>;
    if (out['ok'] != true) throw FsException((out['error'] as String?) ?? 'Unknown error');
    return out;
  }
}
