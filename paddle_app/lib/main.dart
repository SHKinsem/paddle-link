import 'dart:async';
import 'package:flutter/material.dart';
import 'package:paddle_link/paddle_link.dart';
import 'package:paddle_link/paddle_link_ble.dart';
import 'device_page.dart';
import 'recordings_page.dart';

void main() => runApp(const PaddleScopeApp());

class PaddleScopeApp extends StatelessWidget {
  const PaddleScopeApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '桨板曲线',
    theme: ThemeData(colorSchemeSeed: const Color(0xFF00796B), useMaterial3: true),
    darkTheme: ThemeData(colorSchemeSeed: const Color(0xFF00796B), brightness: Brightness.dark, useMaterial3: true),
    home: const ScanPage(),
  );
}

class ScanPage extends StatefulWidget {
  const ScanPage({super.key});
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  final _found = <String, BleDevice>{};
  StreamSubscription<BleDevice>? _scan;
  bool _scanning = false;
  String? _connecting, _error;

  @override
  void initState() {
    super.initState();
    _startScan();
  }

  Future<void> _startScan() async {
    await _scan?.cancel();
    setState(() {
      _found.clear();
      _scanning = true;
      _error = null;
    });
    try {
      await PaddleBleTransport.requestPermissions();
    } catch (e) {
      setState(() => _error = '需要蓝牙权限：$e');
    }
    _scan = PaddleBleTransport.scan().listen(
      (d) => setState(() => _found[d.deviceId] = d),
      onError: (Object e) => setState(() {
        _error = '扫描失败：$e（请打开蓝牙和定位）';
        _scanning = false;
      }),
      onDone: () => mounted ? setState(() => _scanning = false) : null,
    );
  }

  Future<void> _connect(BleDevice d) async {
    await _scan?.cancel();
    setState(() {
      _scanning = false;
      _connecting = d.deviceId;
      _error = null;
    });
    PaddleSession? session;
    try {
      final t = await PaddleBleTransport.connect(d.deviceId);
      session = PaddleSession(t, deviceName: d.name ?? d.deviceId);
      await session.start();
    } catch (e) {
      session?.dispose();
      if (mounted) {
        setState(() => _error = e is PaddleWrongFirmwareException ? '${d.name ?? '这块板子'}：$e' : '连接失败：$e');
      }
      return;
    } finally {
      if (mounted) setState(() => _connecting = null);
    }
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => DevicePage(session: session!)));
    await session.disconnect();
    session.dispose();
    if (mounted) _startScan();
  }

  @override
  void dispose() {
    _scan?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final list = _found.values.toList()..sort((a, b) => (b.rssi ?? -200).compareTo(a.rssi ?? -200));
    return Scaffold(
      appBar: AppBar(
        title: const Text('桨板曲线'),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.folder_open),
            label: const Text('已保存'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RecordingsPage())),
          ),
        ],
      ),
      body: ListView(
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          ListTile(
            title: Text(_scanning ? '正在找板子…' : '找到 ${list.length} 块板子'),
            subtitle: const Text('板子要运行 paddle_bench 固件（蓝牙名 PADDLE-BENCH）'),
            trailing: _scanning
                ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                : FilledButton.tonal(onPressed: _startScan, child: const Text('重新扫描')),
          ),
          const Divider(height: 1),
          for (final d in list)
            ListTile(
              leading: const Icon(Icons.sensors),
              title: Text(d.name ?? '(无名称)'),
              subtitle: Text(
                '${d.deviceId}   信号 ${d.rssi ?? '?'} dBm'
                '${(d.name ?? '').startsWith('PADDLE-LAB') ? '\nTDMA 实验固件，没有曲线数据，需要先刷 paddle_bench' : ''}',
              ),
              isThreeLine: (d.name ?? '').startsWith('PADDLE-LAB'),
              trailing: _connecting == d.deviceId
                  ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.chevron_right),
              onTap: _connecting == null ? () => _connect(d) : null,
            ),
        ],
      ),
    );
  }
}
