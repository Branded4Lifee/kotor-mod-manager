import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'games.dart';
import 'mods/game_tools.dart';
import 'mods/mod_store.dart';
import 'shizuku_bridge.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Copies of the game's saves folder, kept in the app's own storage.
class SaveBackupsPage extends StatefulWidget {
  const SaveBackupsPage({super.key, required this.store, required this.game, required this.tools});

  final ModStore store;
  final KotorGame game;

  /// Gets Shizuku ready and returns the tools, or null if it can't.
  final Future<GameTools?> Function() tools;

  @override
  State<SaveBackupsPage> createState() => _SaveBackupsPageState();
}

class _SaveBackupsPageState extends State<SaveBackupsPage> {
  List<SaveBackup> _backups = const [];
  bool _busy = false;
  String? _progress;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    // Listing backups only reads app storage, so it needs no Shizuku.
    final backups = await GameTools(ShizukuBridge(), widget.store, widget.game, '').saveBackups();
    if (mounted) setState(() => _backups = backups);
  }

  Future<void> _work(Future<String> Function(GameTools tools) action) async {
    setState(() => _busy = true);
    try {
      final tools = await widget.tools();
      if (tools == null) return;
      final message = await action(tools);
      _snack(message);
    } on FsException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      _snack(e.message ?? e.code);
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

  void _onProgress(String message) {
    if (mounted) setState(() => _progress = message);
  }

  Future<void> _backup() => _work((tools) async {
        final b = await tools.backupSaves(_onProgress);
        return 'Backed up ${b.files} files (${formatBytes(b.bytes)}).';
      });

  Future<void> _restore(SaveBackup b) async {
    final ok = await confirm(
      context,
      title: 'Restore this backup?',
      text: 'Saves in the game with the same slot as a save in this backup are replaced by the backup copy. '
          'Other saves stay. Close KOTOR first.',
      action: 'Restore',
    );
    if (!ok) return;
    await _work((tools) async {
      final n = await tools.restoreSaves(b, _onProgress);
      return 'Restored $n files.';
    });
  }

  Future<void> _delete(SaveBackup b) async {
    final ok = await confirm(
      context,
      title: 'Delete this backup?',
      text: 'This only deletes the copy in this app. Your saves in the game stay.',
      action: 'Delete',
      danger: true,
    );
    if (!ok) return;
    await b.dir.delete(recursive: true);
    await _reload();
  }

  void _snack(String text) {
    if (mounted) showSnack(context, text);
  }

  String _label(SaveBackup b) {
    final t = b.time.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Save backups')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy ? null : _backup,
        icon: const Icon(Icons.backup_outlined),
        label: const Text('Back up saves'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
        children: [
          const Notice(
            'Back up your saves before trying big mods. Backups stay in this app until you delete them, '
            'and are lost if you uninstall it.',
          ),
          if (_busy) ProgressPanel(text: _progress),
          if (_backups.isEmpty && !_busy)
            const EmptyState(
              icon: Icons.save_outlined,
              title: 'No backups yet',
              text: 'Tap Back up saves to keep a copy of every save in the game.',
            ),
          if (_backups.isNotEmpty) const SectionTitle('Backups'),
          for (final b in _backups)
            Card(
              child: ListTile(
                leading: const Icon(Icons.inventory_2_outlined, color: AppColors.gold),
                title: Text(_label(b)),
                subtitle: Text('${b.files} files · ${formatBytes(b.bytes)}'),
                trailing: PopupMenuButton<String>(
                  enabled: !_busy,
                  onSelected: (v) => v == 'restore' ? _restore(b) : _delete(b),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'restore', child: ListTile(leading: Icon(Icons.restore), title: Text('Restore'))),
                    PopupMenuItem(
                        value: 'delete',
                        child: ListTile(
                            leading: Icon(Icons.delete_outline, color: AppColors.bad),
                            title: Text('Delete', style: TextStyle(color: AppColors.bad)))),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
