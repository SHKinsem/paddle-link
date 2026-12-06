/// Debug screens for the paddle boards, built on paddle_link: the scan list,
/// live curves, every board parameter, the raw console and phone-side
/// recordings (list, viewer, CSV share). A product app can push
/// [PaddleScanPage] from a hidden menu as its debug mode, or embed single
/// tabs ([LiveTab], [ParamsTab], [ConsoleTab]) on a [PaddleSession] it
/// already holds.
library;

export 'src/chart.dart'
    show
        SeriesSource,
        LiveSource,
        RecordingSource,
        SmoothedSource,
        ChartGroup,
        YScale,
        SeriesPainter,
        AxisLegend,
        axisColors;
export 'src/device_page.dart'
    show PaddleDevicePage, RgbControl, DecodeBenchTile, LiveTab, LiveViewSettings, ParamsTab, ConsoleTab, setLandscape;
export 'src/demo.dart' show PaddleDemoTransport;
export 'src/recordings_page.dart' show PaddleRecordingsPage, PaddleViewerPage;
export 'src/scan_page.dart' show PaddleScanPage;
export 'src/store.dart' show RecordingStore, SavedRecording;
