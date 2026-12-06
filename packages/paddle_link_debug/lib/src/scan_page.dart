import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:paddle_link/paddle_link.dart';
import 'package:paddle_link/paddle_link_ble.dart';
import 'demo.dart';
import 'device_page.dart';
import 'recordings_page.dart';

/// Finds paddle boards nearby and opens the debug page for the one tapped.
/// [title] is shown in the app bar.
class PaddleScanPage extends StatefulWidget {
  final String title;
  const PaddleScanPage({super.key, this.title = '桨板曲线'});
  @override
  State<PaddleScanPage> createState() => _PaddleScanPageState();
}

class _PaddleScanPageState extends State<PaddleScanPage> {
  final _found = <String, BleDevice>{};
  StreamSubscription<BleDevice>? _scan;
  bool _scanning = false;
  String? _connecting, _error;

  @override
  void initState() {
    super.initState();
    // A browser only lists devices from its own chooser, opened by a click.
    if (!kIsWeb) _startScan();
  }

  /// Web: the browser's Bluetooth chooser, then straight to the board.
  Future<void> _pick() async {
    setState(() => _error = null);
    try {
      final d = await PaddleBleTransport.pick();
      if (d != null) await _connect(d);
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = '$e'.contains('globally disabled') || '$e'.contains('not supported')
              ? '这个浏览器不能用蓝牙。请用 Edge 或 Chrome，并确认电脑蓝牙已打开。'
              : '选择设备失败：$e',
        );
      }
    }
  }

  Future<void> _openDemo() async {
    final session = PaddleSession(PaddleDemoTransport(), deviceName: PaddleDemoTransport.name);
    await session.start();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PaddleDevicePage(session: session)));
    await session.disconnect();
    session.dispose();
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
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PaddleDevicePage(session: session!)));
    await session.disconnect();
    session.dispose();
    if (mounted && !kIsWeb) _startScan();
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
        title: Text(widget.title),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.folder_open),
            label: const Text('已保存'),
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PaddleRecordingsPage())),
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
          if (kIsWeb) ...[
            ListTile(
              leading: const Icon(Icons.bluetooth_searching),
              title: const Text('连接板子'),
              subtitle: const Text(
                '点右边按钮，浏览器会弹出蓝牙设备列表，选 PADDLE-NODE-xxxx（或 PADDLE-BENCH）再点“配对”。'
                '中枢也一样连，曲线页下方的“本板”下拉框可以切到中枢收到的其它板子，参数页有中枢收到的板子列表。需要 Edge 或 Chrome，电脑蓝牙要开着。',
              ),
              isThreeLine: true,
              trailing: _connecting != null
                  ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                  : FilledButton.icon(onPressed: _pick, icon: const Icon(Icons.bluetooth), label: const Text('选择板子')),
            ),
          ] else
            ListTile(
              title: Text(_scanning ? '正在找板子…' : '找到 ${list.length} 块板子'),
              subtitle: const Text('板子要运行 paddle_bench 或 paddle_node 固件（蓝牙名 PADDLE-BENCH / PADDLE-NODE-xxxx）'),
              trailing: _scanning
                  ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                  : FilledButton.tonal(onPressed: _startScan, child: const Text('重新扫描')),
            ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.science_outlined),
            title: const Text('演示板子（不用硬件）'),
            subtitle: const Text('假的 paddle_node 中枢（带两块远端板子）：曲线、参数、控制台、录制都能点，用来熟悉界面'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _connecting == null ? _openDemo : null,
          ),
          const Divider(height: 1),
          for (final d in list)
            ListTile(
              leading: const Icon(Icons.sensors),
              title: Text(d.name ?? '(无名称)'),
              subtitle: Text(
                '${d.deviceId}   信号 ${d.rssi ?? '?'} dBm'
                '${(d.name ?? '').startsWith('PADDLE-LAB') ? '\nTDMA 实验固件，没有曲线数据，需要先刷 paddle_bench 或 paddle_node' : ''}',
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
