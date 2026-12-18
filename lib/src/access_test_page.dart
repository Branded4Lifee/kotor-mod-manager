import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'access_test.dart';
import 'games.dart';
import 'shizuku_bridge.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Access test screen: Shizuku status, installed games, and the access test.
class AccessTestPage extends StatefulWidget {
  const AccessTestPage({super.key});

  @override
  State<AccessTestPage> createState() => _AccessTestPageState();
}

class _AccessTestPageState extends State<AccessTestPage> with WidgetsBindingObserver {
  final _bridge = ShizukuBridge();
  late final _test = AccessTest(_bridge);

  ShizukuStatus? _status;
  Map<String, String?> _installed = const {};
  final _log = <TestLine>[];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Shizuku may have been started or stopped while the app was in the background.
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final status = await _bridge.status();
      final installed = await _bridge.packages([for (final g in kotorGames) ...g.packages]);
      if (!mounted) return;
      setState(() {
        _status = status;
        _installed = installed;
        _error = null;
      });
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _grant() async {
    try {
      final ok = await _bridge.requestPermission();
      if (!ok && mounted) {
        _snack('Permission not given. If you chose "don\'t ask again", allow this app in the Shizuku app.');
      }
    } on PlatformException catch (e) {
      _snack(e.message ?? e.code);
    }
    await _refresh();
  }

  Future<void> _runTest(KotorGame game) async {
    setState(() {
      _busy = true;
      _log.clear();
    });
    void log(TestLine line) {
      if (mounted) setState(() => _log.add(line));
    }

    final s = _status;
    if (s != null) {
      log(TestLine(LineKind.info, 'Device: ${s.device}, Android ${s.androidVersion} (API ${s.sdkInt})'));
      log(TestLine(LineKind.info, 'Shizuku: version ${s.version}, mode ${s.mode}'));
    }
    try {
      final uid = await _bridge.bind();
      log(TestLine(LineKind.pass, 'File service started (uid $uid)'));
      final packages = game.packages.where((p) => _installed[p] != null).toList();
      if (packages.isEmpty) {
        log(TestLine(LineKind.warn, '${game.title} not detected; testing the usual folder names anyway'));
        packages.addAll(game.packages);
      } else {
        log(TestLine(LineKind.info, '${game.title} version ${_installed[packages.first]}'));
      }
      for (final p in packages) {
        await _test.run(game, p, log);
      }
    } on PlatformException catch (e) {
      log(TestLine(LineKind.fail, 'Could not start the file service: ${e.message ?? e.code}'));
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  void _snack(String text) {
    if (mounted) showSnack(context, text);
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    final ready = s != null && s.running && s.granted;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Access test'),
        actions: [
          IconButton(onPressed: _busy ? null : _refresh, icon: const Icon(Icons.refresh), tooltip: 'Refresh'),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 32),
        children: [
          const Notice(
            'This checks that the app can open each game\'s folder through Shizuku, write one small test file '
            'there and delete it again, and see the game\'s OBB. Nothing else in the game is changed.',
          ),
          if (_error != null) Notice(_error!, tone: Tone.bad),
          _ShizukuCard(status: s, onGrant: _grant),
          for (final game in kotorGames)
            _GameCard(
              game: game,
              installed: _installed,
              enabled: ready && !_busy,
              onTest: () => _runTest(game),
            ),
          if (_busy) const ProgressPanel(text: 'Testing access…'),
          if (_log.isNotEmpty)
            ReportPanel(
              title: 'Access test report',
              text: _log.map((l) => l.toString()).join('\n'),
              subject: 'KOTOR access test report',
              lines: [
                for (final line in _log)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1),
                    child: Text(
                      line.text,
                      style: monoStyle.copyWith(
                        color: switch (line.kind) {
                          LineKind.pass => AppColors.good,
                          LineKind.warn => AppColors.warn,
                          LineKind.fail => AppColors.bad,
                          LineKind.info => null,
                        },
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _ShizukuCard extends StatelessWidget {
  const _ShizukuCard({required this.status, required this.onGrant});

  final ShizukuStatus? status;
  final VoidCallback onGrant;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final rows = <Widget>[];
    String? help;
    Widget? action;
    if (s == null) {
      rows.add(const Text('Checking...'));
    } else {
      rows
        ..add(_row('Shizuku app', s.shizukuInstalled ? 'installed' : 'not found', s.shizukuInstalled))
        ..add(_row('Shizuku service', s.running ? 'running (${s.mode})' : 'not running', s.running))
        ..add(_row('Permission', s.granted ? 'granted' : 'not granted', s.granted))
        ..add(_row('Device', '${s.device}, Android ${s.androidVersion}', true));
      if (!s.shizukuInstalled) {
        help = 'Install Shizuku from the Play Store, then come back.';
      } else if (!s.running) {
        help = 'Open Shizuku and start it with wireless debugging (or root). '
            'It needs starting again after every reboot.';
      } else if (s.preV11) {
        help = 'This Shizuku is too old. Update it from the Play Store.';
      } else if (!s.granted) {
        action = FilledButton(onPressed: onGrant, child: const Text('Allow Shizuku access'));
      }
    }
    return Panel(
      title: 'Shizuku',
      icon: Icons.admin_panel_settings_outlined,
      children: [
        ...rows,
        if (help != null) Notice(help, tone: Tone.warn),
        if (action != null) Padding(padding: const EdgeInsets.only(top: 8), child: action),
      ],
    );
  }

  Widget _row(String label, String value, bool good) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Icon(good ? Icons.check_circle_rounded : Icons.cancel_rounded,
              size: 18, color: good ? AppColors.good : AppColors.bad),
          const SizedBox(width: 10),
          SizedBox(width: 120, child: Text(label, style: const TextStyle(color: AppColors.textDim))),
          Expanded(child: Text(value, overflow: TextOverflow.ellipsis)),
        ],
      ),
    );
  }
}

class _GameCard extends StatelessWidget {
  const _GameCard({required this.game, required this.installed, required this.enabled, required this.onTest});

  final KotorGame game;
  final Map<String, String?> installed;
  final bool enabled;
  final VoidCallback onTest;

  @override
  Widget build(BuildContext context) {
    final found = game.packages.where((p) => installed[p] != null).toList();
    final subtitle = found.isEmpty ? 'Not detected' : 'Installed: ${found.first} (${installed[found.first]})';
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
        leading: const Icon(Icons.sports_esports_outlined, color: AppColors.gold),
        title: Text(game.title),
        subtitle: Text(subtitle),
        trailing: FilledButton.tonal(onPressed: enabled ? onTest : null, child: const Text('Run test')),
      ),
    );
  }
}

