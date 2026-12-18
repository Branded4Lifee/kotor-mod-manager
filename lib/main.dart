import 'package:flutter/material.dart';

import 'src/mods_page.dart';

void main() => runApp(const KotorModManagerApp());

class KotorModManagerApp extends StatelessWidget {
  const KotorModManagerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KOTOR Mod Manager',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.green,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: const ModsPage(),
    );
  }
}
