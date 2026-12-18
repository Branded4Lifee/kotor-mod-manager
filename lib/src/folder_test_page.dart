import 'package:flutter/material.dart';

import 'games.dart';
import 'mods/folder_test.dart';
import 'mods/game_tools.dart';
import 'mods/mod_store.dart';
import 'mods/obb_test.dart';
import 'shizuku_bridge.dart';
import 'ui/widgets.dart';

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

  String _obbText(ObbTestResult r) => [
        'OBB music test',
        'Test tracks: ${r.donor ?? 'none'}, under ${r.musicFiles} music names',
        'Opening movie swapped: ${r.movie ? 'yes' : 'no'}',
        'Logos swapped: ${r.logos.isEmpty ? 'none' : r.logos.join(', ')}',
        if (r.notes.isNotEmpty) 'Notes: ${r.notes.join(' ')}',
        '',
        'Formats:',
        ...r.formats,
        '',
        'Music names:',
        r.musicNames.join(', '),
      ].join('\n');

  String _folderText(FolderTestResult r) => [
        'Folder test',
        '${r.written.length} test files written: the tone for ${r.musicFiles} music tracks, '
            'and ${r.dialogs.length} dialogs changed.',
        if (r.hidden.isNotEmpty) 'Hidden by override: ${r.hidden.join(', ')}',
        ...r.musicPlaces,
        ...r.notes,
      ].join('\n');

  VoidCallback? get _restoreObb => _busy || !_obbIn
      ? null
      : () => _workObb((t) async {
            await t.restore(_say);
            setState(() {
              _obbResult = null;
              _done = 'The original patch OBB is back.';
            });
          });

  VoidCallback? get _removeFiles => _busy || _installed.isEmpty
      ? null
      : () => _work((t) async {
            final n = await t.remove(_say);
            setState(() {
              _result = null;
              _done = 'Removed $n test files.';
            });
          });

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final obb = _obbResult;
    return Scaffold(
      appBar: AppBar(title: const Text('Game folder test')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 32),
        children: [
          const Notice(
            'Make a game folder report and share it, so the installer can be fitted to how your copy of the game '
            'stores its files. The older tests further down are already done.',
          ),
          if (_busy) ProgressPanel(text: _progress),
          if (_error != null) Notice(_error!, tone: Tone.bad, title: 'That didn\'t work'),
          if (_done != null) Notice(_done!, tone: Tone.good),

          if (_installed.isNotEmpty)
            Notice(
              'The folder test left ${_installed.length} test files in the game, including changed Endar Spire '
              'dialogs. Remove them before you play.',
              tone: Tone.warn,
              title: 'Test files are in the game',
              action: FilledButton.icon(
                onPressed: _removeFiles,
                icon: const Icon(Icons.delete_outline),
                label: Text('Remove test files (${_installed.length})'),
              ),
            ),
          if (_obbIn)
            Notice(
              'The OBB music test tracks are in the game. Put the original OBB back before you play.',
              tone: Tone.warn,
              title: 'Test music is in the game',
              action: FilledButton.icon(
                onPressed: _restoreObb,
                icon: const Icon(Icons.restore_rounded),
                label: const Text('Put the original OBB back'),
              ),
            ),

          // Report
          const SectionTitle('Game folder report'),
          Panel(
            title: 'What\'s in the game folders',
            icon: Icons.summarize_outlined,
            children: [
              const Text(
                  'Lists the game\'s folders, OBB contents and the formats of its music, sound, voice and lip-sync '
                  'files. It only reads; nothing in the game changes.'),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => _work((t) async {
                          final text = await t.report(_say);
                          setState(() => _report = text);
                        }),
                icon: const Icon(Icons.description_outlined),
                label: const Text('Make a game folder report'),
              ),
            ],
          ),
          if (_report != null)
            ReportPanel(title: 'Game folder report', text: _report!, subject: 'KOTOR game folder report'),
          const SizedBox(height: 12),
          Card(
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              leading: const Icon(Icons.history_rounded),
              title: const Text('Older tests'),
              subtitle: const Text('Already done; kept for checking a new game version'),
              childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              children: [
                // OBB test
                const SectionTitle('OBB music test'),
                Panel(
                  title: 'Music and movies in the patch OBB',
                  icon: Icons.library_music_outlined,
                  trailing: StatusPill(_obbIn ? 'In the game' : 'Not in', tone: _obbIn ? Tone.warn : Tone.info),
                  children: [
                    const Text(
                        'The original patch OBB is kept in this app first, and Put the original OBB back returns it.'),
                    const SizedBox(height: 8),
                    const BulletList([
                      'Music: two pieces of the game\'s own music under every track name, one plain WAV for the '
                          'numbered tracks and one MP3 for the named ones like the menu theme.',
                      'Movies: the legal notice in place of the Aspyr and BioWare logos and the opening movie of a new game.',
                      'Needs free space for a copy of the patch OBB and takes a few minutes.',
                    ]),
                    const SizedBox(height: 12),
                    Text('Then', style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 4),
                    const StepList([
                      'Start KOTOR and watch the logos: does the legal notice show in place of one?',
                      'Listen to the main menu: its normal theme, a different piece of KOTOR music, or nothing?',
                      'Start a new game: does the opening movie show the legal notice?',
                      'Come back here, tap Share on the result to send it, then tap Put the original OBB back.',
                    ]),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: _busy || _obbIn
                          ? null
                          : () => _workObb((t) async {
                                final res = await t.install(_say);
                                setState(() => _obbResult = res);
                              }),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Put test music in the OBB'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _restoreObb,
                      icon: const Icon(Icons.restore_rounded),
                      label: const Text('Put the original OBB back'),
                    ),
                  ],
                ),
                if (obb != null) ...[
                  Notice(
                    '${obb.donor ?? 'The test tracks'} went in for ${obb.musicFiles} music tracks'
                    '${obb.movie ? ', the legal notice for the opening movie' : ''}'
                    '${obb.logos.isNotEmpty ? ', and the legal notice for ${obb.logos.join(' and ')}' : ''}.',
                    tone: Tone.good,
                    title: 'Test music is in',
                  ),
                  ReportPanel(title: 'OBB test result', text: _obbText(obb), subject: 'KOTOR OBB test result'),
                ],

                // Folder test
                const SectionTitle('Folder test'),
                Panel(
                  title: 'Music, movies and areas in folders',
                  icon: Icons.folder_open_outlined,
                  trailing: StatusPill(_installed.isEmpty ? 'Not in' : '${_installed.length} files in',
                      tone: _installed.isEmpty ? Tone.info : Tone.warn),
                  children: [
                    BulletList([
                      'Music: a steady tone in a STREAMMUSIC folder, and beeps under the same name in capitals.',
                      'Movies: the legal notice in place of the Aspyr logo (movies) and the BioWare logo (MOVIES).',
                      'Areas: a copy of the Endar Spire module with every dialog line changed to '
                          '"${FolderTest.testLine}".',
                    ]),
                    const SizedBox(height: 12),
                    Text('Then', style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 4),
                    const StepList([
                      'Start KOTOR. Watch the logos and listen to the main menu.',
                      'Start a new game. Trask\'s lines show the test line if the modules folder works.',
                      'Come back here and tap Remove test files. Your saves aren\'t touched.',
                    ]),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _work((t) async {
                                final res = await t.install(_say);
                                setState(() => _result = res);
                              }),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Put test files in'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _removeFiles,
                      icon: const Icon(Icons.delete_outline),
                      label: Text('Remove test files (${_installed.length})'),
                    ),
                  ],
                ),
                if (r != null) ...[
                  if (r.hidden.isNotEmpty)
                    Notice(
                      'These dialogs are also in override, which the game reads first, so they won\'t show the test '
                      'line: ${r.hidden.join(', ')}. Switch off mods that change them and Apply, then try again.',
                      tone: Tone.warn,
                    ),
                  ReportPanel(title: 'Folder test result', text: _folderText(r), subject: 'KOTOR folder test result'),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
