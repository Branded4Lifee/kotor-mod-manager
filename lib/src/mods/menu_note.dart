import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../games.dart';
import '../patcher/formats/gff.dart';
import '../shizuku_bridge.dart';
import 'mod.dart';
import 'mod_store.dart';

/// Writes a short line on the game's main menu saying how many mods are on
/// and which were added last. The full list stays in the app, since people
/// can run thousands of mods.
///
/// The Android game keeps its menu layouts (.gui files) in the patch OBB's
/// override folder. The app copies the main menu layout, adds one text
/// label to it, and puts it in the game's override folder, which the game
/// reads before the OBB. The copy comes out again when no mod is on.
class MenuNote {
  MenuNote(this.bridge, this.store, this.game, this.package);

  final ShizukuBridge bridge;
  final ModStore store;
  final KotorGame game;
  final String package;

  static const tag = 'LBL_KMM_MODS';

  File get _recordFile => File('${store.root}/menu_note/${game.id}.json');

  /// The two lines of text for [mods] (every mod, on or off).
  static String text(List<Mod> mods) {
    final on = mods.where((m) => m.enabled).toList()..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    String short(String s) => s.length <= 28 ? s : '${s.substring(0, 27)}…';
    final count = on.length == 1 ? '1 mod on' : '${on.length} mods on';
    final latest = on.take(3).map((m) => short(m.name)).join(', ');
    return 'KOTOR Mod Manager: $count\nLatest: $latest';
  }

  /// Every control in [s], panels' children included.
  static Iterable<GffStruct> controls(GffStruct s) sync* {
    final list = s['CONTROLS'];
    if (list is! List<GffStruct>) return;
    for (final c in list) {
      yield c;
      yield* controls(c);
    }
  }

  static String _tagOf(GffStruct c) => ((c['TAG'] as String?) ?? '').toUpperCase();

  /// True for the main menu layout: it has the New Game and Load Game
  /// buttons.
  static bool isMainMenu(Gff gui) {
    final tags = controls(gui.root).map(_tagOf).toSet();
    return tags.contains('BTN_NEWGAME') && tags.contains('BTN_LOADGAME');
  }

  static GffStruct _clone(GffStruct s) => GffStruct(s.type, [
        for (final f in s.fields)
          GffField(
            f.label,
            f.type,
            switch (f.value) {
              final GffStruct v => _clone(v),
              final List<GffStruct> v => [for (final x in v) _clone(x)],
              final List<double> v => List<double>.of(v),
              final LocString v => v.copy(),
              final Uint8List v => Uint8List.fromList(v),
              final Object v => v,
            },
          ),
      ]);

  static int _int(GffStruct? s, String label) => (s?[label] as num?)?.toInt() ?? 0;

  /// [gui] with the mod line added at the bottom left, replacing an earlier
  /// one. The label copies the look of a label already in the menu.
  static Gff addLabel(Gff gui, String text) {
    final root = gui.root;
    final list = (root['CONTROLS'] as List<GffStruct>?) ?? <GffStruct>[];
    if (root['CONTROLS'] == null) root.set('CONTROLS', GffType.list, list);
    list.removeWhere((c) => _tagOf(c) == tag);

    final all = controls(root).toList();
    GffStruct? template;
    for (final c in all) {
      if (_int(c, 'CONTROLTYPE') == 4 && c['TEXT'] is GffStruct) {
        template = c;
        break;
      }
    }
    template ??= all.where((c) => c['TEXT'] is GffStruct).firstOrNull;

    final label = template == null ? GffStruct() : _clone(template);
    label.fields.removeWhere(
        (f) => const {'CONTROLS', 'HILIGHT', 'SELECTED', 'MOVETO', 'BORDER', 'SCROLLBAR', 'PROTOITEM'}.contains(f.label));
    label.set('CONTROLTYPE', GffType.int32, 4);
    label.set('TAG', GffType.string, tag);
    var id = 0;
    for (final c in all) {
      if (_int(c, 'ID') >= id) id = _int(c, 'ID') + 1;
    }
    label.set('ID', GffType.int32, id);

    final textStruct = label['TEXT'] is GffStruct ? label['TEXT'] as GffStruct : GffStruct();
    textStruct.set('TEXT', GffType.string, text);
    textStruct.set('STRREF', GffType.dword, 0xFFFFFFFF);
    textStruct.set('ALIGNMENT', GffType.dword, 17); // left, middle
    if (textStruct['FONT'] == null) textStruct.set('FONT', GffType.resref, 'fnt_d16x16');
    if (textStruct['COLOR'] == null) textStruct.set('COLOR', GffType.vector, [1.0, 1.0, 1.0]);
    label.set('TEXT', GffType.struct, textStruct);

    final ext = root['EXTENT'] as GffStruct?;
    var w = _int(ext, 'WIDTH'), h = _int(ext, 'HEIGHT');
    if (w <= 0 || h <= 0) {
      for (final c in all) {
        final e = c['EXTENT'] as GffStruct?;
        w = [w, _int(e, 'LEFT') + _int(e, 'WIDTH')].reduce((a, b) => a > b ? a : b);
        h = [h, _int(e, 'TOP') + _int(e, 'HEIGHT')].reduce((a, b) => a > b ? a : b);
      }
    }
    if (w <= 0) w = 800;
    if (h <= 0) h = 600;
    final lineH = [_int(template?['EXTENT'] as GffStruct?, 'HEIGHT'), 20].reduce((a, b) => a > b ? a : b);
    final boxH = lineH * 2;
    final box = GffStruct()
      ..set('LEFT', GffType.int32, (w * 0.02).round())
      ..set('TOP', GffType.int32, h - boxH - (h * 0.02).round())
      ..set('WIDTH', GffType.int32, (w * 0.5).round())
      ..set('HEIGHT', GffType.int32, boxH);
    label.set('EXTENT', GffType.struct, box);
    list.add(label);
    return gui;
  }

  Future<Map<String, dynamic>> _record() async =>
      await _recordFile.exists() ? jsonDecode(await _recordFile.readAsString()) as Map<String, dynamic> : {};

  Future<void> _save(Map<String, dynamic> r) async {
    await _recordFile.parent.create(recursive: true);
    await _recordFile.writeAsString(jsonEncode(r));
  }

  /// Makes the menu line match [mods]. [modNames] are the lower-case
  /// override names the enabled mods install; a menu layout a mod ships is
  /// left to that mod. Returns what happened, for the apply log.
  Future<String> sync(List<Mod> mods, Set<String> modNames, String overrideDir) async {
    final r = await _record();
    final written = ((r['written'] as Map?) ?? {}).cast<String, dynamic>();
    final on = mods.any((m) => m.enabled);

    Future<void> removeOurs(String name) async {
      final path = '$overrideDir/$name';
      final st = await bridge.stat(path);
      if (st['exists'] == true && st['size'] == written[name]) await bridge.delete(path);
      written.remove(name);
    }

    if (!on) {
      for (final n in written.keys.toList()) {
        await removeOurs(n);
      }
      r['written'] = written;
      await _save(r);
      return 'Menu line removed';
    }

    final dir = obbDir(storageRoots.first, package);
    String? patch;
    for (final f in await bridge.list(dir)) {
      if (!f.isDir && f.name.startsWith('patch.') && f.name.endsWith('.obb')) patch = '$dir/${f.name}';
    }
    if (patch == null) throw const FileSystemException('Couldn\'t find the game\'s patch OBB for the menu layout');

    final tmp = Directory('${store.root}/menu_note/tmp');
    await tmp.create(recursive: true);
    try {
      final entries = await bridge.zipList(patch);
      final guis = [for (final e in entries) if (e.name.toLowerCase().endsWith('.gui')) e.name];
      Future<Gff?> load(String entry) async {
        final out = File('${tmp.path}/x.gui');
        await bridge.zipExtract(patch!, entry, out.path);
        try {
          return Gff.read(await out.readAsBytes());
        } catch (_) {
          return null;
        }
      }

      // Main menu layouts, by entry name. The ones named like a main menu
      // are checked first; the rest only if none of those is it.
      var known = ((r['menus'] as List?) ?? []).cast<String>();
      if (r['patchSize'] != entries.length || known.isEmpty) {
        final named = guis.where((g) => g.toLowerCase().contains('main')).toList();
        known = [];
        for (final g in named) {
          final gui = await load(g);
          if (gui != null && isMainMenu(gui)) known.add(g);
        }
        if (known.isEmpty) {
          for (final g in guis.where((g) => !named.contains(g))) {
            final gui = await load(g);
            if (gui != null && isMainMenu(gui)) known.add(g);
          }
        }
        r['menus'] = known;
        r['patchSize'] = entries.length;
      }
      if (known.isEmpty) {
        await _save(r);
        return 'Couldn\'t find the main menu layout among ${guis.length} menu files, so no menu line was added';
      }

      final line = text(mods);
      await bridge.mkdirs(overrideDir);
      final done = <String>[];
      for (final entry in known) {
        final name = entry.substring(entry.lastIndexOf('/') + 1).toLowerCase();
        if (modNames.contains(name)) {
          if (written.containsKey(name)) written.remove(name);
          continue;
        }
        final path = '$overrideDir/$name';
        final st = await bridge.stat(path);
        if (st['exists'] == true && st['size'] != written[name]) continue; // someone else's file
        final gui = await load(entry);
        if (gui == null) continue;
        final out = File('${tmp.path}/$name')..writeAsBytesSync(addLabel(gui, line).write());
        await bridge.copyIn(path, out.path);
        written[name] = await out.length();
        done.add(name);
      }
      for (final n in written.keys.where((n) => !known.any((k) => k.toLowerCase().endsWith('/$n'))).toList()) {
        await removeOurs(n);
      }
      r['written'] = written;
      await _save(r);
      return done.isEmpty ? 'Menu line left out: a mod or your own file has the menu layout' : 'Menu line added to ${done.join(', ')}';
    } finally {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    }
  }
}
