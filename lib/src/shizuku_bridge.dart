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

  /// Starts the file service and returns the uid it runs as.
  Future<int> bind() async => (await _channel.invokeMethod<int>('bind')) ?? -1;

  /// Version name of each installed package, or null when it isn't installed.
  Future<Map<String, String?>> packages(List<String> names) async {
    final raw = await _channel.invokeMapMethod<String, String?>('packages', {'names': names});
    return raw ?? const {};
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

  Future<Map<String, dynamic>> _fs(String method, Map<String, Object> args) async {
    final json = await _channel.invokeMethod<String>(method, args);
    final out = jsonDecode(json ?? '{}') as Map<String, dynamic>;
    if (out['ok'] != true) throw FsException((out['error'] as String?) ?? 'Unknown error');
    return out;
  }
}
