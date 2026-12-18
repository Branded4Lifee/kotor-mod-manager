import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'access_test_page.dart';
import 'shizuku_bridge.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Sets up how the app reaches the game's files: its own helper through
/// Wireless debugging (no other app needed), or the Shizuku app.
class AccessSetupPage extends StatefulWidget {
  const AccessSetupPage({super.key});

  @override
  State<AccessSetupPage> createState() => _AccessSetupPageState();
}

class _AccessSetupPageState extends State<AccessSetupPage> with WidgetsBindingObserver {
  final _bridge = ShizukuBridge();
  final _port = TextEditingController();
  final _code = TextEditingController();
  ShizukuStatus? _status;
  bool _busy = false;
  String? _message;
  Tone _messageTone = Tone.info;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _port.dispose();
    _code.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final s = await _bridge.status();
      if (mounted) setState(() => _status = s);
    } on PlatformException catch (e) {
      _say(e.message ?? e.code, Tone.bad);
    }
  }

  void _say(String text, Tone tone) {
    if (mounted) {
      setState(() {
        _message = text;
        _messageTone = tone;
      });
    }
  }

  Future<void> _step(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on PlatformException catch (e) {
      _say(e.message ?? e.code, Tone.bad);
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  Future<void> _pair() => _step(() async {
        final notifications = await _bridge.pairStart();
        if (!notifications) {
          _say(
              'Notifications are off for this app, so the code box can\'t show. Use "Pair by typing the port" '
              'below, with Settings and this app side by side.',
              Tone.warn);
          return;
        }
        _say(
            'Now open Wireless debugging and tap "Pair device with pairing code". Then pull down the '
            'notification shade and type the code into the KOTOR Mod Manager notification.',
            Tone.info);
        // Pick up the result when pairing finishes in the background.
        _poll?.cancel();
        var ticks = 0;
        _poll = Timer.periodic(const Duration(seconds: 3), (t) async {
          if (++ticks > 200 || !mounted) return t.cancel();
          await _refresh();
          if (_status?.helperRunning == true) {
            t.cancel();
            _say('Paired, and game file access is on.', Tone.good);
          }
        });
      });

  Future<void> _pairManual() => _step(() async {
        final port = int.tryParse(_port.text.trim());
        final code = _code.text.trim();
        if (port == null || code.length < 6) {
          _say('Type the port (the number after the colon in the IP address) and the 6-digit code.', Tone.warn);
          return;
        }
        await _bridge.pairManual(port, code);
        _say('Paired. Turning on game file access…', Tone.info);
        final text = await _bridge.helperStart();
        _say(text, Tone.good);
      });

  Future<void> _start() => _step(() async {
        _say('Turning on game file access…', Tone.info);
        final text = await _bridge.helperStart();
        _say(text, Tone.good);
      });

  Future<void> _stop() => _step(() async {
        await _bridge.helperStop();
        _say('Game file access is off until you turn it on again.', Tone.info);
      });

  @override
  Widget build(BuildContext context) {
    final s = _status;
    final (String label, Tone tone) = switch (s) {
      null => ('Checking', Tone.info),
      _ when s.helperRunning => ('On, built in', Tone.good),
      _ when s.running && s.granted => ('On, through Shizuku', Tone.good),
      _ when s.adbPaired => ('Paired, turns on when needed', Tone.info),
      _ when s.running => ('Shizuku asks on first use', Tone.info),
      _ => ('Not set up', Tone.bad),
    };
    return Scaffold(
      appBar: AppBar(
        title: const Text('Game file access'),
        actions: [IconButton(onPressed: _busy ? null : _refresh, icon: const Icon(Icons.refresh), tooltip: 'Refresh')],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 32),
        children: [
          const Notice(
            'Android keeps other apps out of a game\'s folders. This app gets in the way a computer does over a '
            'debugging cable, using your phone\'s Wireless debugging. Nothing is sent off the phone.',
          ),
          Panel(
            title: 'Status',
            icon: Icons.key_outlined,
            trailing: StatusPill(label, tone: tone),
            children: [
              if (s != null)
                BulletList([
                  'Wireless debugging: ${s.wirelessDebugging ? 'on' : 'off'}',
                  'Paired with this app: ${s.adbPaired ? 'yes' : 'not yet'}',
                  'Built-in helper: ${s.helperRunning ? 'running' : 'not running'}',
                  'Shizuku: ${!s.shizukuInstalled ? 'not installed (not needed)' : s.running ? 'running' : 'installed, not running'}',
                ]),
              if (_message != null) Notice(_message!, tone: _messageTone),
              if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
            ],
          ),
          Panel(
            title: 'Built in (no other app needed)',
            icon: Icons.wifi_tethering,
            children: [
              const Text('One-time setup:'),
              const SizedBox(height: 6),
              const StepList([
                'Turn on Developer options: Settings > About phone > Software information, then tap Build number 7 times.',
                'In Developer options, turn on Wireless debugging. Wi-Fi has to be connected; internet isn\'t needed.',
                'Tap Pair below, then tap "Pair device with pairing code" in Wireless debugging.',
                'Pull down the notification shade and type the 6-digit code into this app\'s notification.',
              ]),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _bridge.openDeveloperOptions(),
                    icon: const Icon(Icons.settings_outlined),
                    label: const Text('Open Developer options'),
                  ),
                  FilledButton.icon(
                    onPressed: _busy ? null : _pair,
                    icon: const Icon(Icons.link),
                    label: const Text('Pair'),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'After the phone restarts, Wireless debugging must be on again. The app turns access back on by '
                'itself when you tap Apply, or you can do it here.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _start,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Turn on access'),
                  ),
                  if (s?.helperRunning == true)
                    TextButton.icon(
                      onPressed: _busy ? null : _stop,
                      icon: const Icon(Icons.stop),
                      label: const Text('Turn off'),
                    ),
                ],
              ),
            ],
          ),
          Panel(
            title: 'Pair by typing the port',
            icon: Icons.keyboard_outlined,
            children: [
              Text(
                'If the notification doesn\'t show, open Settings and this app side by side. The pairing screen '
                'shows an address like 192.168.1.5:37123 and a code. Type the number after the colon and the code.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _port,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Port'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _code,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Pairing code'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(onPressed: _busy ? null : _pairManual, child: const Text('Pair')),
              ),
            ],
          ),
          Panel(
            title: 'Or use Shizuku',
            icon: Icons.extension_outlined,
            children: [
              Text(
                'If you already use the Shizuku app, start it and the app uses it when the built-in helper is off.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccessTestPage())),
                  icon: const Icon(Icons.verified_user_outlined),
                  label: const Text('Access test'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text('Wireless debugging support uses libadb-android (Apache 2.0).',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.textDim)),
        ],
      ),
    );
  }
}
