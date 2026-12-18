import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'games.dart';
import 'mods/folder_test.dart';
import 'mods/game_tools.dart';
import 'mods/mod_store.dart';
import 'mods/obb_test.dart';
import 'shizuku_bridge.dart';

/// Puts test files in the game's music and modules folders so one play of
/// the game shows which folders it reads, then removes them.
class FolderTestPage extends StatefulWidget {
  const FolderTestPage({super.key, required this.store, required this.game, required this.tools});

  final ModStore store;
  final KotorGame game;
  final Future<GameTools?> Function() tools;

  @override
  State<FolderTestPage> createState() => _FolderTestPageState();
}

class _FolderTestPageState extends State<FolderTestPage> {
  List<String> _installed = const [];
  FolderTestResult? _result;
  bool _busy = false;
  String? _progress;
  String? _error;
  String? _done;
  String? _report;
  bool _obbIn = false;
  ObbTestResult? _obbResult;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final list = await FolderTest(ShizukuBridge(), widget.store, widget.game, '').installed();
    final obb = await ObbTest(ShizukuBridge(), widget.store, widget.game, '').current();
    if (mounted) {
      setState(() {
        _installed = list;
        _obbIn = obb != null;
      });
    }
  }

  Future<void> _workObb(Future<void> Function(ObbTest test) action) =>
      _work((t) => action(ObbTest(t.bridge, widget.store, widget.game, t.package)));

  Future<void> _work(Future<void> Function(FolderTest test) action) async {
    setState(() {
      _busy = true;
      _error = null;
      _done = null;
    });
    try {
      final tools = await widget.tools();
      if (tools == null) return;
      await action(FolderTest(tools.bridge, widget.store, widget.game, tools.package));
    } on Exception catch (e) {
      _error = '$e';
    } finally {
      await _reload();
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  void _say(String m) {
    if (mounted) setState(() => _progress = m);
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final title = Theme.of(context).textTheme.titleMedium;
    return Scaffold(
      appBar: AppBar(title: const Text('Game folder test')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          const Text(
            'The Android game keeps its areas, music, sounds and movies inside the OBB. Mods for those go into '
            'folders next to override, and this test shows whether the game reads them.',
          ),
          const SizedBox(height: 12),
          Text('OBB music test', style: title),
          const Text('The game ignored music and movies in its folders, so this test adds them to the patch OBB '
              'instead. The original patch OBB is kept in this app first, and Put the original OBB back returns it.\n'
              '• Music: one short piece of the game\'s own music under the name of every music track, so you '
              'hear the same piece everywhere the game reads the patch OBB.\n'
              '• Movies: the legal notice in place of the Aspyr and BioWare logos, and of the opening movie of a '
              'new game.\n'
              'It needs free space for a copy of the patch OBB, and it takes a few minutes.\n\n'
              'Then start KOTOR: does the legal notice show in place of a logo? Listen to the main menu: normal '
              'music, the same short piece, or nothing? Start a new game: does the opening movie show the legal notice? Then '
              'come back and tap Put the original OBB back.'),
          const SizedBox(height: 8),
          if (!_busy) ...[
            FilledButton(
              onPressed: _obbIn
                  ? null
                  : () => _workObb((t) async {
                        final res = await t.install(_say);
                        setState(() => _obbResult = res);
                      }),
              child: const Text('Put test music in the OBB'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: !_obbIn
                  ? null
                  : () => _workObb((t) async {
                        await t.restore(_say);
                        setState(() {
                          _obbResult = null;
                          _done = 'The original patch OBB is back.';
                        });
                      }),
              child: const Text('Put the original OBB back'),
            ),
          ],
          if (_obbResult != null) ...[
            Text('${_obbResult!.donor ?? 'The test track'} went in for ${_obbResult!.musicFiles} music tracks'
                '${_obbResult!.movie ? ', the legal notice for the opening movie' : ''}'
                '${_obbResult!.logos.isNotEmpty ? ', and the legal notice for ${_obbResult!.logos.join(' and ')}' : ''}.'),
            SelectableText('Music names: ${_obbResult!.musicNames.join(', ')}\n\n'
                'Formats:\n${_obbResult!.formats.join('\n')}'),
            for (final n in _obbResult!.notes) Text(n),
          ],
          const SizedBox(height: 16),
          Text('Folder test', style: title),
          Text('What it does', style: title),
          const Text('• Music: every music track gets a steady tone in a STREAMMUSIC folder, and beeps under the '
              'same name in capitals. Which one you hear shows the spelling the game wants.\n'
              '• Movies: the legal notice replaces the Aspyr logo (movies folder) and the BioWare logo (MOVIES '
              'folder) at startup.\n'
              '• Areas: a copy of the Endar Spire module goes into the modules folder, with every dialog line '
              'changed to "${FolderTest.testLine}".\n'
              'Only new files are written, and Remove test files takes them out again.'),
          const SizedBox(height: 12),
          Text('Then', style: title),
          const Text('1. Start KOTOR. Watch the logos: does the legal notice show in place of the Aspyr logo, the '
              'BioWare logo, or neither? Then listen to the main menu: normal music, a steady tone, or beeps.\n'
              '2. Start a new game. Trask\'s lines show the test line if the modules folder works. Listen to the '
              'Endar Spire\'s music too, since the menu may not use the music folder.\n'
              '3. Come back here and tap Remove test files. Your saves aren\'t touched, but don\'t keep playing '
              'with the test files in place.'),
          const SizedBox(height: 16),
          if (_busy) ...[
            const LinearProgressIndicator(),
            if (_progress != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_progress!)),
          ] else ...[
            FilledButton(
              onPressed: () => _work((t) async {
                final res = await t.install(_say);
                setState(() => _result = res);
              }),
              child: const Text('Put test files in'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () => _work((t) async {
                final text = await t.report(_say);
                setState(() => _report = text);
              }),
              child: const Text('Make a game folder report'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _installed.isEmpty
                  ? null
                  : () => _work((t) async {
                        final n = await t.remove(_say);
                        setState(() {
                          _result = null;
                          _done = 'Removed $n test files.';
                        });
                      }),
              child: Text('Remove test files (${_installed.length})'),
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          if (_done != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_done!)),
          if (r != null) ...[
            const SizedBox(height: 16),
            Text('Result', style: title),
            Text('${r.written.length} test files written: the tone for ${r.musicFiles} music tracks, and '
                '${r.dialogs.length} dialogs changed.'),
            if (r.hidden.isNotEmpty)
              Text(
                'These dialogs are also in override, which the game reads first, so they won\'t show the test '
                'line: ${r.hidden.join(', ')}. Switch off mods that change them and Apply, then try again.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            for (final p in r.musicPlaces) Text(p),
            for (final n in r.notes) Text(n),
          ],
          if (_report != null) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(child: Text('Report', style: title)),
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _report!));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Report copied')));
                  },
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy'),
                ),
              ],
            ),
            SelectableText(_report!, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
          ],
        ],
      ),
    );
  }
}
