import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
}
