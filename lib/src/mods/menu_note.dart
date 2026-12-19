import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../games.dart';
import '../patcher/formats/gff.dart';
import '../shizuku_bridge.dart';
import 'mod.dart';
import 'mod_store.dart';
import 'obb_mods.dart';

/// Writes a short line on the game's main menu saying how many mods are on
/// and which were added last. The full list stays in the app, since people
/// can run thousands of mods.
///
/// The Android game keeps its menu layouts (.gui files) in the patch OBB's
/// override folder, and uses those over copies in its own override folder.
/// The app copies the main menu layout, adds one text label to it, and puts
/// it back into the patch OBB (see ObbMods). The OBB goes back to the
/// original layout when no mod is on.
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

  /// True for the main menu layout: it has New Game and Load Game buttons.
  static bool isMainMenu(Gff gui) {
    final tags = controls(gui.root).map(_tagOf).toList();
    return tags.any((t) => t.contains('NEWGAME') || t.contains('NEW_GAME')) &&
        tags.any((t) => t.contains('LOADGAME') || t.contains('LOAD_GAME'));
  }

  /// True for a layout file named as the main menu (mainmenu.gui,
  /// mainmenu16x12.gui and so on), whatever its buttons are called.
  static bool isMainMenuName(String entry) =>
      entry.substring(entry.lastIndexOf('/') + 1).toLowerCase().startsWith('mainmenu');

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
    String fontOf(GffStruct c) => (((c['TEXT'] as GffStruct?)?['FONT'] as String?) ?? '').toLowerCase();
    int heightOf(GffStruct c) => _int(c['EXTENT'] as GffStruct?, 'HEIGHT');
    // A small text label is the best model; full-screen picture labels
    // (fnt_console, the size of the whole menu) are not.
    GffStruct? template;
    for (final c in all) {
      if (_int(c, 'CONTROLTYPE') == 4 && c['TEXT'] is GffStruct && fontOf(c) != 'fnt_console' &&
          heightOf(c) > 0 && heightOf(c) <= 64) {
        template = c;
        break;
      }
    }
    template ??= all.where((c) => _int(c, 'CONTROLTYPE') == 6 && c['TEXT'] is GffStruct).firstOrNull;
    template ??= all.where((c) => c['TEXT'] is GffStruct && heightOf(c) <= 64).firstOrNull;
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
    final font = ((textStruct['FONT'] as String?) ?? '').toLowerCase();
    if (font.isEmpty || font == 'fnt_console') textStruct.set('FONT', GffType.resref, 'dialogfont16x16');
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
    final lineH = _int(template?['EXTENT'] as GffStruct?, 'HEIGHT').clamp(20, 40);
    final boxH = lineH * 2;
    final box = GffStruct()
      ..set('LEFT', GffType.int32, (w * 0.02).round())
      ..set('TOP', GffType.int32, (h - boxH - (h * 0.02).round()).clamp(0, h))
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

  /// Makes the menu layouts with the mod line for [mods]. The game uses the
  /// layouts in its patch OBB over copies in its override folder, so they go
  /// into the patch OBB: the result is the files to add there (by name in
  /// the OBB) and a line for the apply log. Copies earlier builds put in
  /// [overrideDir] are removed. [modNames] are the install keys the enabled
  /// mods use; a menu layout a mod ships is left to that mod.
  Future<({Map<String, ObbFile> files, String note})> prepare(
      List<Mod> mods, Set<String> modNames, String overrideDir) async {
    final r = await _record();
    final written = ((r['written'] as Map?) ?? {}).cast<String, dynamic>();
    for (final name in written.keys.toList()) {
      final path = '$overrideDir/$name';
      final st = await bridge.stat(path);
      if (st['exists'] == true && st['size'] == written[name]) await bridge.delete(path);
      written.remove(name);
    }
    r['written'] = written;

    if (!mods.any((m) => m.enabled)) {
      await _save(r);
      return (files: <String, ObbFile>{}, note: 'Menu line removed');
    }

    final dir = obbDir(storageRoots.first, package);
    String? patch;
    for (final f in await bridge.list(dir)) {
      if (!f.isDir && f.name.startsWith('patch.') && f.name.endsWith('.obb')) patch = '$dir/${f.name}';
    }
    if (patch == null) throw const FileSystemException('Couldn\'t find the game\'s patch OBB for the menu layout');

    final tmp = Directory('${store.root}/menu_note/tmp');
    final outDir = Directory('${store.root}/menu_note/out');
    await tmp.create(recursive: true);
    if (await outDir.exists()) await outDir.delete(recursive: true);
    await outDir.create(recursive: true);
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
        // Every layout with the main menu's buttons, and any named as the
        // main menu: the phone may use a layout other than mainmenu.gui.
        known = [];
        for (final g in guis) {
          final gui = await load(g);
          if (gui != null && (isMainMenu(gui) || (isMainMenuName(g) && g.toLowerCase().endsWith('.gui')))) known.add(g);
        }
        r['menus'] = known;
        r['patchSize'] = entries.length;
      }
      await _save(r);
      if (known.isEmpty) {
        return (
          files: <String, ObbFile>{},
          note: 'Couldn\'t find the main menu layout among ${guis.length} menu files, so no menu line was added',
        );
      }

      final line = text(mods);
      final files = <String, ObbFile>{};
      for (final entry in known) {
        final name = entry.substring(entry.lastIndexOf('/') + 1).toLowerCase();
        if (modNames.contains(name) || modNames.contains('override/$name')) continue;
        final gui = await load(entry);
        if (gui == null) continue;
        final bytes = addLabel(gui, line).write();
        final out = File('${outDir.path}/$name');
        await out.writeAsBytes(bytes, flush: true);
        files[entry] = (source: out.path, tag: 'menu:${sha1.convert(bytes)}');
      }
      return (
        files: files,
        note: files.isEmpty
            ? 'Menu line left out: a mod has the menu layout'
            : 'Menu line added to ${files.keys.map((k) => k.substring(k.lastIndexOf('/') + 1)).join(', ')} in the patch OBB',
      );
    } finally {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    }
  }
}
