import 'package:flutter/material.dart';
import 'package:paddle_link_debug/paddle_link_debug.dart';

/// 桨板曲线: the debug screens from paddle_link_debug as a standalone app.
void main() => runApp(const PaddleScopeApp());

class PaddleScopeApp extends StatelessWidget {
  const PaddleScopeApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '桨板曲线',
    theme: ThemeData(colorSchemeSeed: const Color(0xFF00796B), useMaterial3: true),
    darkTheme: ThemeData(colorSchemeSeed: const Color(0xFF00796B), brightness: Brightness.dark, useMaterial3: true),
    home: const PaddleScanPage(),
  );
}
