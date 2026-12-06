# paddle-link

手机端连接桨板霍尔板（XIAO nRF52840，固件 `paddle_bench` / `paddle_node`，在
SHKinsem/xiao-nrf52840-firmware）的 Flutter 模块。产品 App 把它当依赖引入，拿到干净的
API 和数据流，数据怎么处理、怎么展示由产品 App 自己决定。

| 目录 | 是什么 | 给谁用 |
|---|---|---|
| `packages/paddle_link` | 核心：扫描连接、数据流、参数、校准、录制/CSV。**没有界面** | 产品 App 直接依赖 |
| `packages/paddle_link_debug` | 调试界面：扫描列表、实时曲线、全部参数、控制台、录制回看、节点/校准面板 | 产品 App 的“调试模式”入口 |
| `apps/paddle_scope` | 示例 App「桨板曲线」，只是 `paddle_link_debug` 的壳；同一份代码还出**电脑网页版**（Edge/Chrome 网页蓝牙，见该目录 README） | 台架测试、现场调试 |

## 产品 App 怎么接

```yaml
dependencies:
  paddle_link:
    git: {url: https://github.com/SHKinsem/paddle-link.git, path: packages/paddle_link}
  paddle_link_debug:   # 可选：调试模式
    git: {url: https://github.com/SHKinsem/paddle-link.git, path: packages/paddle_link_debug}
```

```dart
import 'package:paddle_link/paddle_link.dart';
import 'package:paddle_link/paddle_link_ble.dart';

await PaddleLink.requestPermissions();
final board = await PaddleLink.scan().firstWhere((b) => b.kind == PaddleBoardKind.node);
final session = await PaddleLink.connect(board);   // 已读好参数和校准

session.readings.listen((r) {
  r.tUs;        // 板子时钟，微秒，单调（已处理回绕和重启）
  r.hallMt;     // 霍尔 x y z，mT；关掉的轴是 null，不是 0
  r.accG; r.gyroDps; r.magUt; r.tempC;
  r.outputs;    // 校准输出（bendA / twist …），没校准或缺轴时为 null
});
session.samples;          // 原始计数（PaddleSample），要自己换算时用
session.addListener(...); // 状态变化（≤10 次/秒）：config / node / calibration / stats / connected

await session.calZero();              // 现场取零点（桨静止 2 秒）
await session.setRate(200);           // 以及 setHallRange / setAccFs / … 全部参数
await session.saveSettings();         // 存为开机默认（paddle_node）
await session.writeCalibration(cal);  // 写入校准（PaddleCalibration）

await session.disconnect();
session.dispose();
```

连的是中枢（paddle_node 0.5+ 设成 `role hub`）时，还能拿到它转发的其他板子：

```dart
session.remoteReadings.listen((r) => r.slot / r.name / r.reading);  // 每块板每个样本，物理单位
session.remotes;   // slot -> RemoteNode：名字、频率、量程、电池、信号、丢包、最近的样本
```

中枢→手机的数据（特征 `6e5a0005`）0.6.2 起是差分 + 位打包压缩（`PackCodec`，每条通知一块板最多
16 个样本，单条独立可解），0.5.x 的不压缩格式也照收。固件测试向量逐值一致，编码结果逐字节一致。
解码速度：22 块板 × 100 Hz，云端约 100 ns/样本（一个核的 0.02%）；手机上可在“参数 → 手机解码速度测试”实测。

调试模式：`Navigator.push(MaterialPageRoute(builder: (_) => const PaddleScanPage()))`，
或者对已有的 session 打开 `PaddleDevicePage(session: s)`，也可以只嵌 `LiveTab` / `ParamsTab` / `ConsoleTab`。

### 数据约定

- 校准公式（板子存校准，手机算输出）：`out[i] = Σj M[i][j]·(B[j] − B0[j] − TC[j]·(T − TREF))`，
  B 单位 µT，T 是霍尔芯片温度。没有温度时省略温度项，和板端 `cal now` 一致。
- 关掉的传感器/轴永远是 null 或 CSV 空格，不补 0。
- 丢包只计数不补点：`session.gaps.missing`；参数改动导致的计数器重启记在 `restarts`，不算丢包。
- 手机端录制 `.pbr` = 蓝牙包原样 + 参数和校准快照，`RecordingData.decode` 读回，`writeCsv` 导出。

## 开发

```bash
(cd packages/paddle_link && flutter analyze && flutter test)
(cd packages/paddle_link_debug && flutter analyze && flutter test)
(cd apps/paddle_scope && flutter analyze && flutter test)
```

- BLE 用 universal_ble 1.2.0（BSD-3），不用 flutter_blue_plus（2.x 许可证不合适）。
- APK 在云端编译，不在笔记本上编译；不用 GitHub Actions。
- 固件 status 行格式只追加字段，不改已有字段；新字段在这里加解析和测试。
- 历史：2026-12-04 从 SHKinsem/watch-link（`packages/paddle_link`、`paddle_app`）连历史一起搬来。
