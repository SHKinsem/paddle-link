# 桨板曲线（paddle_scope）

手机连霍尔测试板（`paddle_bench` 固件，蓝牙名 `PADDLE-BENCH`）：

- **曲线**：霍尔 XYZ（mT）、加速度（g）、合加速度、角速度（°/s）、磁力计（µT）实时曲线，1–60 秒窗口，
  暂停画面、霍尔去零点，点图例隐藏某一轴。顶部显示设定频率、手机实收点数/秒、丢包数、MTU 和连接间隔。
- **参数**：采样频率 10–1000 Hz、eco 定时、采集/推送开关、各传感器开关、霍尔平均次数和量程、加速度/角速度量程、
  IMU 输出频率、SPI 时钟、发射功率、板载灯、板端统计。量程类需要 paddle_bench 0.2 及以上。
- **控制台**：直接发固件命令（`help`、`status` 等）。
- **录制**：右上角红点开始/停止。数据原样存到手机（`.pbr`，蓝牙包原样 + 参数快照），录制中参数锁定。
  “已保存”里可以回看（双指缩放、拖动）、导出 CSV（按物理单位，关闭的传感器留空）、分享原始文件、重命名、删除。

代码：协议和状态在 `packages/paddle_link`（纯 Dart + universal_ble 适配层），本目录只有界面。

```bash
(cd packages/paddle_link && flutter test)      # 协议、单位换算、录制文件、会话
(cd paddle_app && flutter analyze && flutter test)
ORG_GRADLE_PROJECT_linkAppKeystore=/mnt/project-files/link-app/link-app-test.keystore \
  flutter build apk --release --target-platform android-arm64
```

包名 `com.atomylab.paddle_scope`，和 link_app 用同一把测试签名，可与其他测试 App 并存安装。
