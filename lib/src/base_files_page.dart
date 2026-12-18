import 'dart:io';

import 'package:flutter/material.dart';

import 'games.dart';
import 'mods/game_tools.dart';
import 'mods/mod_store.dart';
import 'patcher/base_files.dart';
import 'patcher/formats/twoda.dart';
import 'shizuku_bridge.dart';
import 'ui/widgets.dart';

/// Finds the game's untouched 2DA tables and dialog.tlk and copies them
/// into the app, where the patcher will start from them.
class BaseFilesPage extends StatefulWidget {
  const BaseFilesPage({super.key, required this.store, required this.game, required this.tools});

  final ModStore store;
  final KotorGame game;
  final Future<GameTools?> Function() tools;

  @override
  State<BaseFilesPage> createState() => _BaseFilesPageState();
}

class _BaseFilesPageState extends State<BaseFilesPage> {
  BaseInfo? _info;
  List<String> _tables = const [];
  BaseScan? _scan;
  bool _busy = false;
  String? _progress;
  String? _error;

  BaseFiles get _local => BaseFiles(ShizukuBridge(), widget.store.root, widget.game, '');

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final info = await _local.info();
    final tables = await _local.twoDaNames();
    if (mounted) {
      setState(() {
        _info = info;
        _tables = tables;
      });
    }
  }

  Future<void> _work(Future<void> Function(BaseFiles base) action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final tools = await widget.tools();
      if (tools == null) return;
      await action(BaseFiles(tools.bridge, widget.store.root, widget.game, tools.package));
    } catch (e) {
      _error = '$e';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
      await _reload();
    }
  }

  Future<void> _find() => _work((base) async {
        setState(() => _progress = 'Looking in the game folder and OBB…');
        final scan = await base.scan();
        if (mounted) setState(() => _scan = scan);
      });

  Future<void> _copy() => _work((base) async {
        final scan = _scan ?? await base.scan();
        await base.copyIn(scan, (line) {
          if (mounted) setState(() => _progress = line);
        });
      });

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final scan = _scan;
    return Scaffold(
      appBar: AppBar(title: const Text('Base game files')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          const Notice(
            'Installer mods edit the game\'s own tables and text. The app keeps untouched copies of them here, '
            'taken from your install, and never shares them.',
          ),
          Panel(
            title: info == null ? 'Nothing copied yet' : 'Copied',
            icon: info == null ? Icons.cloud_download_outlined : Icons.check_circle_outline,
            children: [
              if (info == null)
                const Text('Tap Look for base files, then Copy them into the app.')
              else ...[
                Wrap(spacing: 8, runSpacing: 8, children: [
                  StatusPill('${info.twoDas} tables', tone: Tone.good),
                  StatusPill('${info.tlkLines} text lines', tone: Tone.good),
                  StatusPill('${info.scripts} scripts', tone: Tone.good),
                ]),
                const SizedBox(height: 8),
                Text('From ${info.source}\n${info.time.toLocal()}', style: Theme.of(context).textTheme.bodySmall),
              ],
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                  child: OutlinedButton(onPressed: _busy ? null : _find, child: const Text('Look for base files')),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    onPressed: _busy || (scan != null && !scan.usable) ? null : _copy,
                    child: const Text('Copy into the app'),
                  ),
                ),
              ]),
            ],
          ),
          if (info != null) for (final w in info.warnings) Notice(w, tone: Tone.warn),
          if (_busy) ProgressPanel(text: _progress),
          if (_error != null) Notice(_error!, tone: Tone.bad),
          if (scan != null) ...[
            const SectionTitle('What was found'),
            Panel(children: [
              BulletList([
                ...scan.notes,
                if (scan.key != null) 'chitin.key: ${scan.key}',
                if (scan.dialogTlk != null) 'dialog.tlk: ${scan.dialogTlk}',
              ]),
            ]),
          ],
          if (_tables.isNotEmpty) ...[
            SectionTitle('Tables (${_tables.length})'),
            Card(
              child: ExpansionTile(
                title: const Text('Browse tables'),
                children: [
                  for (final t in _tables)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.table_rows_outlined, size: 18),
                      title: Text(t),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => TwoDAViewPage(file: File('${_local.twoDaDir}/$t')),
                      )),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Shows one 2DA table as text, read with the app's own 2DA reader.
class TwoDAViewPage extends StatelessWidget {
  const TwoDAViewPage({super.key, required this.file});

  final File file;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(file.uri.pathSegments.last)),
      body: FutureBuilder<String>(
        future: file.readAsBytes().then((b) {
          final t = TwoDA.read(b);
          return '${t.rowCount} rows, ${t.columns.length} columns\n\n${t.toText()}';
        }),
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('${snap.error}'));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          return SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            scrollDirection: Axis.horizontal,
            child: SingleChildScrollView(
              child: SelectableText(snap.data!, style: monoStyle),
            ),
          );
        },
      ),
    );
  }
}
