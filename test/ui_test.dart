import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kotor_mod_manager/src/access_setup_page.dart';
import 'package:kotor_mod_manager/src/shizuku_bridge.dart';
import 'package:kotor_mod_manager/src/ui/theme.dart';
import 'package:kotor_mod_manager/src/ui/widgets.dart';

void main() {
  testWidgets('shared widgets lay out with the app theme', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: ListView(children: const [
          SectionTitle('Load order', trailing: Text('2 of 3 on')),
          Notice('A note', tone: Tone.warn, title: 'Heads up'),
          StatusPill('Shizuku ready', tone: Tone.good),
          Panel(title: 'Panel', icon: Icons.info, children: [StepList(['One', 'Two']), BulletList(['A', 'B'])]),
          ProgressPanel(text: 'Copying', value: 0.5),
          EmptyState(icon: Icons.layers, title: 'No mods yet', text: 'Import one'),
          ReportPanel(title: 'Report', text: 'line 1\nline 2'),
        ]),
      ),
    ));
    expect(find.text('LOAD ORDER'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Share'), 200);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Share'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('access is ready through the helper or through Shizuku', () {
    expect(const ShizukuStatus({'helperRunning': true}).ready, isTrue);
    expect(const ShizukuStatus({'running': true, 'granted': true}).ready, isTrue);
    expect(const ShizukuStatus({'running': true, 'adbPaired': true}).ready, isFalse);
  });

  testWidgets('game file access page shows its status and pairing steps', (tester) async {
    const channel = MethodChannel('kmm/shizuku');
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'status') {
        return {'wirelessDebugging': true, 'adbPaired': true, 'helperRunning': false, 'shizukuInstalled': false};
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const AccessSetupPage()));
    await tester.pumpAndSettle();
    expect(find.text('Paired, turns on when needed'), findsOneWidget);
    expect(find.text('Wireless debugging: on'), findsOneWidget);
    final button = find.ancestor(of: find.text('Turn on access'), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(calls, contains('helperStart'));
    expect(tester.takeException(), isNull);
  });
}
