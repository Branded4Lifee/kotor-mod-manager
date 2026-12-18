import 'package:flutter/material.dart';

import 'mods/mod_store.dart';
import 'mods/profile.dart';

/// Saved mod setups. Switching profile changes the list; Apply changes the
/// game.
class ProfilesPage extends StatefulWidget {
  const ProfilesPage({super.key, required this.store});

  final ModStore store;

  @override
  State<ProfilesPage> createState() => _ProfilesPageState();
}

class _ProfilesPageState extends State<ProfilesPage> {
  ModStore get store => widget.store;

  Future<void> _saveCurrent() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save current setup'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Name, e.g. Full playthrough'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    await store.saveProfile(name);
    if (mounted) setState(() {});
  }

  Future<void> _use(Profile p) async {
    await store.useProfile(p);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Switched to ${p.name}. Tap Apply to game to install it.')),
    );
    Navigator.pop(context);
  }

  Future<void> _delete(Profile p) async {
    await store.deleteProfile(p);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Profiles')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _saveCurrent,
        icon: const Icon(Icons.save),
        label: const Text('Save current'),
      ),
      body: store.profiles.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'A profile remembers which mods are on, their order and their options. '
                  'Save one to switch between setups later.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
              children: [
                for (final p in store.profiles)
                  Card(
                    child: ListTile(
                      title: Text(p.name),
                      subtitle: Text('${p.enabledCount} mods on'),
                      onTap: () => _use(p),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        tooltip: 'Delete',
                        onPressed: () => _delete(p),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
