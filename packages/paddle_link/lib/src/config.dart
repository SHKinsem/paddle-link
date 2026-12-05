/// The board's adjustable parameters as read back from the `status` console
/// command, plus the conversion from raw counts to physical units.
final class PaddleConfig {
  static const rates = [10, 25, 50, 100, 200, 250, 500, 1000];
  static const hallAvgs = [1, 2, 4, 8, 16, 32];
  static const hallAxesChoices = ['xyz', 'xz', 'x', 'z', 'y'];
  static const hallOss = [1, 2, 4, 8, 16];
  static const hallTempcos = ['off', 'ndfeb', 'smco', 'ferrite'];
  static const hallRanges = [75, 150, 300]; // TMAG5170A2, mT
  static const accRanges = [2, 4, 8, 16]; // g
  static const accRangesDso32 = [4, 8, 16, 32]; // g, LSM6DSO32
  static const gyroRanges = [125, 250, 500, 1000, 2000]; // dps
  static const imuOdrs = [104, 208, 416, 833, 1666]; // Hz
  static const spiKhzChoices = [125, 250, 500, 1000, 2000, 4000, 8000];

  final int rateHz, spiKhz, txDbm;
  final bool ecoTiming, acqOn, streamOn;
  final bool hallOn, imuOn, magOn, norOn, lastApplyOk, usbPowered;
  final int hallAvg, hallRangeMt, accFsG, gyroFsDps, imuOdrHz;

  /// paddle_bench 0.3+: converted Hall channels ("xyz", "z", ...), Hall reads
  /// averaged per sample as set, and as actually used at the current rate.
  final String hallAxes;
  final int hallOs, hallOsEff;
  final bool hasHallOs;

  /// Chip magnet-tempco correction (off/ndfeb/smco/ferrite) and whether the
  /// chip temperature is sent with every sample. hasTempco: firmware knows both.
  final String hallTempco;
  final bool xtemp, hasTempco;

  /// False on paddle_bench 0.1, which has no `rng` line: the ranges are then
  /// the fixed 0.1 values and cannot be changed.
  final bool hasRanges;
  final String firmware;

  const PaddleConfig({
    this.rateHz = 100,
    this.spiKhz = 1000,
    this.txDbm = 0,
    this.ecoTiming = false,
    this.acqOn = true,
    this.streamOn = true,
    this.hallOn = true,
    this.imuOn = true,
    this.magOn = true,
    this.norOn = true,
    this.lastApplyOk = true,
    this.usbPowered = false,
    this.hallAvg = 4,
    this.hallRangeMt = 150,
    this.accFsG = 16,
    this.gyroFsDps = 2000,
    this.imuOdrHz = 208,
    this.hallAxes = 'xyz',
    this.hallOs = 1,
    this.hallOsEff = 1,
    this.hasHallOs = false,
    this.hallTempco = 'off',
    this.xtemp = false,
    this.hasTempco = false,
    this.hasRanges = false,
    this.firmware = 'paddle_bench 0.1',
  });

  /// Parses the `cfg`, `pwr` and (0.2+) `rng` lines printed by `status`.
  static PaddleConfig parseStatus(Iterable<String> lines) {
    var c = const PaddleConfig();
    for (final raw in lines) {
      final l = raw.trim();
      Match? m;
      if ((m = RegExp(
            r'^cfg rate (\d+) Hz, spi (\d+) kHz, timing (\w+), acq (\w+), stream (\w+), tx (-?\d+) dBm',
          ).firstMatch(l)) !=
          null) {
        c = c.copyWith(
          rateHz: int.parse(m![1]!),
          spiKhz: int.parse(m[2]!),
          ecoTiming: m[3] == 'eco',
          acqOn: m[4] == 'on',
          streamOn: m[5] == 'on',
          txDbm: int.parse(m[6]!),
        );
      } else if ((m = RegExp(
            r'^pwr hall (\w+), imu (\w+), mag (\w+), nor (\w+) \(last apply (\w+)\), usb (\w+)',
          ).firstMatch(l)) !=
          null) {
        c = c.copyWith(
          hallOn: m![1] == 'on',
          imuOn: m[2] == 'on',
          magOn: m[3] == 'on',
          norOn: m[4] == 'on',
          lastApplyOk: m[5] == 'ok',
          usbPowered: m[6] == 'yes',
        );
      } else if ((m = RegExp(
            r'^rng hall avg (\d+)x range (\d+) mT, acc (\d+) g, gyro (\d+) dps, odr (\d+) Hz(?:, fw (.+))?',
          ).firstMatch(l)) !=
          null) {
        c = c.copyWith(
          hallAvg: int.parse(m![1]!),
          hallRangeMt: int.parse(m[2]!),
          accFsG: int.parse(m[3]!),
          gyroFsDps: int.parse(m[4]!),
          imuOdrHz: int.parse(m[5]!),
          hasRanges: true,
          firmware: m[6]?.trim() ?? 'paddle_bench 0.2',
        );
      } else if ((m = RegExp(
            r'^hal2 axes (\w+), os (\d+)x, os_eff (\d+)x(?:, tc (\w+), xtemp (\w+))?',
          ).firstMatch(l)) !=
          null) {
        c = c.copyWith(hallAxes: m![1], hallOs: int.parse(m[2]!), hallOsEff: int.parse(m[3]!), hasHallOs: true);
        if (m[4] != null) c = c.copyWith(hallTempco: m[4], xtemp: m[5] == 'on', hasTempco: true);
      }
    }
    return c;
  }

  PaddleConfig copyWith({
    int? rateHz,
    int? spiKhz,
    int? txDbm,
    bool? ecoTiming,
    bool? acqOn,
    bool? streamOn,
    bool? hallOn,
    bool? imuOn,
    bool? magOn,
    bool? norOn,
    bool? lastApplyOk,
    bool? usbPowered,
    int? hallAvg,
    int? hallRangeMt,
    int? accFsG,
    int? gyroFsDps,
    int? imuOdrHz,
    String? hallAxes,
    int? hallOs,
    int? hallOsEff,
    bool? hasHallOs,
    String? hallTempco,
    bool? xtemp,
    bool? hasTempco,
    bool? hasRanges,
    String? firmware,
  }) => PaddleConfig(
    rateHz: rateHz ?? this.rateHz,
    spiKhz: spiKhz ?? this.spiKhz,
    txDbm: txDbm ?? this.txDbm,
    ecoTiming: ecoTiming ?? this.ecoTiming,
    acqOn: acqOn ?? this.acqOn,
    streamOn: streamOn ?? this.streamOn,
    hallOn: hallOn ?? this.hallOn,
    imuOn: imuOn ?? this.imuOn,
    magOn: magOn ?? this.magOn,
    norOn: norOn ?? this.norOn,
    lastApplyOk: lastApplyOk ?? this.lastApplyOk,
    usbPowered: usbPowered ?? this.usbPowered,
    hallAvg: hallAvg ?? this.hallAvg,
    hallRangeMt: hallRangeMt ?? this.hallRangeMt,
    accFsG: accFsG ?? this.accFsG,
    gyroFsDps: gyroFsDps ?? this.gyroFsDps,
    imuOdrHz: imuOdrHz ?? this.imuOdrHz,
    hallAxes: hallAxes ?? this.hallAxes,
    hallOs: hallOs ?? this.hallOs,
    hallOsEff: hallOsEff ?? this.hallOsEff,
    hasHallOs: hasHallOs ?? this.hasHallOs,
    hallTempco: hallTempco ?? this.hallTempco,
    xtemp: xtemp ?? this.xtemp,
    hasTempco: hasTempco ?? this.hasTempco,
    hasRanges: hasRanges ?? this.hasRanges,
    firmware: firmware ?? this.firmware,
  );

  Scales get scales => Scales(hallRangeMt: hallRangeMt, accFsG: accFsG, gyroFsDps: gyroFsDps);

  Map<String, Object> toJson() => {
    'rate_hz': rateHz,
    'spi_khz': spiKhz,
    'tx_dbm': txDbm,
    'timing': ecoTiming ? 'eco' : 'precise',
    'hall_on': hallOn,
    'imu_on': imuOn,
    'mag_on': magOn,
    'nor_on': norOn,
    'hall_avg': hallAvg,
    'hall_range_mt': hallRangeMt,
    'acc_fs_g': accFsG,
    'gyro_fs_dps': gyroFsDps,
    'imu_odr_hz': imuOdrHz,
    if (hasHallOs) 'hall_axes': hallAxes,
    if (hasHallOs) 'hall_os': hallOs,
    if (hasHallOs) 'hall_os_eff': hallOsEff,
    if (hasTempco) 'hall_tempco': hallTempco,
    if (hasTempco) 'xtemp': xtemp,
    'firmware': firmware,
  };

  static PaddleConfig fromJson(Map<String, Object?> j) {
    int i(String k, int d) => (j[k] as num?)?.toInt() ?? d;
    bool b(String k) => j[k] as bool? ?? true;
    return PaddleConfig(
      rateHz: i('rate_hz', 100),
      spiKhz: i('spi_khz', 1000),
      txDbm: i('tx_dbm', 0),
      ecoTiming: j['timing'] == 'eco',
      hallOn: b('hall_on'),
      imuOn: b('imu_on'),
      magOn: b('mag_on'),
      norOn: b('nor_on'),
      hallAvg: i('hall_avg', 4),
      hallRangeMt: i('hall_range_mt', 150),
      accFsG: i('acc_fs_g', 16),
      gyroFsDps: i('gyro_fs_dps', 2000),
      imuOdrHz: i('imu_odr_hz', 208),
      hallAxes: j['hall_axes'] as String? ?? 'xyz',
      hallOs: i('hall_os', 1),
      hallOsEff: i('hall_os_eff', 1),
      hasHallOs: j.containsKey('hall_os'),
      hallTempco: j['hall_tempco'] as String? ?? 'off',
      xtemp: j['xtemp'] as bool? ?? false,
      hasTempco: j.containsKey('hall_tempco'),
      hasRanges: j.containsKey('hall_range_mt'),
      firmware: j['firmware'] as String? ?? 'paddle_bench',
    );
  }
}

/// Raw-count-to-unit factors for the 12 channels.
final class Scales {
  final int hallRangeMt, accFsG, gyroFsDps;
  const Scales({this.hallRangeMt = 150, this.accFsG = 16, this.gyroFsDps = 2000});

  /// LSM6DSO / LSM6DSO32 datasheet sensitivities (the same per range).
  static const _accMgPerLsb = {2: 0.061, 4: 0.122, 8: 0.244, 16: 0.488, 32: 0.976};
  static const _gyroMdpsPerLsb = {125: 4.375, 250: 8.75, 500: 17.5, 1000: 35.0, 2000: 70.0};

  /// mT per count (TMAG5170: B = code * range / 32768).
  double get hall => hallRangeMt / 32768.0;

  /// g per count.
  double get acc => (_accMgPerLsb[accFsG] ?? accFsG / 32.768) / 1000.0;

  /// deg/s per count.
  double get gyro => (_gyroMdpsPerLsb[gyroFsDps] ?? gyroFsDps / 28.57) / 1000.0;

  /// µT per count (LIS2MDL 1.5 mG/LSB).
  static const double mag = 0.15;

  double factor(int channel) => channel < 3
      ? hall
      : channel < 6
      ? acc
      : channel < 9
      ? gyro
      : mag;
}

/// Channel names and units, index-aligned with [PaddleSample.raw].
abstract final class Channels {
  static const names = [
    'Hall X', 'Hall Y', 'Hall Z', //
    'Acc X', 'Acc Y', 'Acc Z',
    'Gyro X', 'Gyro Y', 'Gyro Z',
    'Mag X', 'Mag Y', 'Mag Z',
  ];
  static const csvNames = [
    'hall_x_mT', 'hall_y_mT', 'hall_z_mT', //
    'acc_x_g', 'acc_y_g', 'acc_z_g',
    'gyro_x_dps', 'gyro_y_dps', 'gyro_z_dps',
    'mag_x_uT', 'mag_y_uT', 'mag_z_uT',
  ];
  static const groupUnits = ['mT', 'g', '°/s', 'µT'];
  static const groupNames = ['霍尔', '加速度', '角速度', '磁力计'];
}
