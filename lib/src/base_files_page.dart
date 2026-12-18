import 'dart:io';

import 'package:flutter/material.dart';

import 'games.dart';
import 'mods/game_tools.dart';
import 'mods/mod_store.dart';
import 'patcher/base_files.dart';
import 'patcher/formats/twoda.dart';
import 'shizuku_bridge.dart';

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
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Patcher mods edit the game\'s own tables and text. The app keeps untouched copies of them here, '
            'taken from your install, and never shares them.',
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              title: Text(info == null ? 'Nothing copied yet' : '${info.twoDas} tables, ${info.tlkLines} text lines, ${info.scripts} scripts'),
              subtitle: info == null ? null : Text('From ${info.source}\n${info.time.toLocal()}'),
            ),
          ),
          if (info != null)
            for (final w in info.warnings)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(w, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          if (_busy) ...[
            const LinearProgressIndicator(),
            if (_progress != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_progress!)),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            FilledButton.tonal(onPressed: _busy ? null : _find, child: const Text('Look for base files')),
            FilledButton(
              onPressed: _busy || (scan != null && !scan.usable) ? null : _copy,
              child: const Text('Copy them into the app'),
            ),
          ]),
          if (scan != null) ...[
            const SizedBox(height: 12),
            Text('What was found', style: Theme.of(context).textTheme.titleMedium),
            for (final n in scan.notes) Text('• $n'),
            if (scan.key != null) Text('• chitin.key: ${scan.key}'),
            if (scan.dialogTlk != null) Text('• dialog.tlk: ${scan.dialogTlk}'),
          ],
          if (_tables.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Tables (${_tables.length})', style: Theme.of(context).textTheme.titleMedium),
            for (final t in _tables)
              ListTile(
                dense: true,
                title: Text(t),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => TwoDAViewPage(file: File('${_local.twoDaDir}/$t')),
                )),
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
              child: SelectableText(snap.data!, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ),
          );
        },
      ),
    );
  }
}
