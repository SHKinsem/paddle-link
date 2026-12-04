# 桨板曲线（paddle_scope）

手机连霍尔板（`paddle_bench` 固件蓝牙名 `PADDLE-BENCH`，`paddle_node` 固件蓝牙名 `PADDLE-NODE-xxxx`）。
界面全部来自 `packages/paddle_link_debug`，本目录只是一个壳：

- **曲线**：霍尔 XYZ（mT）、加速度（g）、合加速度、角速度（°/s）、磁力计（µT）实时曲线，1–60 秒窗口，
  暂停画面、霍尔去零点，点图例隐藏某一轴。顶部显示设定频率、手机实收点数/秒、丢包数、MTU 和连接间隔。
- **参数**：采样频率 10–1000 Hz、eco 定时、采集/推送开关、各传感器开关、霍尔平均次数和量程、加速度/角速度量程、
  IMU 输出频率、SPI 时钟、发射功率、板载灯、板端统计。量程类需要 paddle_bench 0.2 及以上。
- **节点（paddle_node）**：自检状态、开机次数、参数存为开机默认 / 恢复出厂默认；校准（输出名、系数、零点），
  “现场取零点”按钮；曲线页显示校准后的输出，录制和 CSV 带校准输出列。
- **控制台**：直接发固件命令（`help`、`status` 等）。
- **录制**：右上角红点开始/停止。数据原样存到手机（`.pbr`，蓝牙包原样 + 参数快照），录制中参数锁定。
  “已保存”里可以回看（双指缩放、拖动）、导出 CSV（按物理单位，关闭的传感器留空）、分享原始文件、重命名、删除。

```bash
cd apps/paddle_scope && flutter analyze && flutter test
# 签名：Gradle 属性 linkAppKeystore 指向测试签名文件（不在仓库里）
flutter build apk --release --target-platform android-arm64
```

包名 `com.atomylab.paddle_scope`，和 link_app 用同一把测试签名，可覆盖安装旧版。
