import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'core/cloud/local_stream_proxy.dart';
import 'core/cloud/pan_resolver.dart';
import 'core/metadata/media_meta_service.dart';
import 'core/sources/default_subscription_bootstrap.dart';
import 'core/sources/source_manager.dart';
import 'core/storage/storage_service.dart';
import 'core/utils/device_profile.dart';
import 'core/utils/http_client.dart';
import 'ui/shell/cupo_shell.dart';
import 'ui/theme/cupo_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await CupoDeviceProfile.init();

  // Configure obsidian system chrome on mobile & desktop window on macOS/Windows.
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: CupoColors.canvas,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  final storage = StorageService();
  await storage.init();

  final httpClient = HttpClient();
  final mediaMetaService = MediaMetaService(
    storage: storage,
    httpClient: httpClient,
  );
  final streamProxy = LocalStreamProxy(dohResolver: httpClient.dohResolver);
  final panResolver = PanResolver(
    storage: storage,
    streamProxy: streamProxy,
  );
  final sourceManager = SourceManager(
    storage: storage,
    httpClient: httpClient,
    panResolver: panResolver,
    mediaMetaService: mediaMetaService,
  );

  await sourceManager.init();

  const bootstrap = DefaultSubscriptionBootstrap();
  if (bootstrap.isEnabled) {
    await bootstrap.applyOfflineFallbackIfNeeded(sourceManager);
  }

  unawaited(sourceManager.loadHome());
  unawaited(sourceManager.updateService.cleanupStaleApks());
  unawaited(sourceManager.updateService.checkForUpdate(silent: true));

  if (bootstrap.isEnabled) {
    unawaited(
      bootstrap.refreshRemoteSilently(sourceManager).then((updated) {
        if (updated) {
          unawaited(sourceManager.loadHome(forceRefresh: true));
        }
      }).catchError((_) {}),
    );
  }

  runApp(CupoXApp(sourceManager: sourceManager));

  if (!kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux)) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _configureDesktopWindow(retryOnNull: true);
    });
  }
}

// Desktop-only window setup. Guarded so the mobile build never touches the
// window_manager API surface (which differs between 0.5.x and 0.7.x).
void _configureDesktopWindow({bool retryOnNull = false}) {
  if (kIsWeb || Platform.isAndroid || Platform.isIOS) return;
  // window_manager 0.5.x 的 API 全是 Future，且没有 getCurrent()/toNative()。
  // 桌面端配置失败不影响移动端，这里整体吞掉异常。
  () async {
    try {
      final win = WindowManager.instance;
      await win.ensureInitialized();
      await win.setTitle('CupO-X');
      await win.setMinimumSize(const Size(960, 620));
      await win.setSize(const Size(1280, 780));
      await win.center();
    } catch (_) {
      // Ignore if the platform channel is unavailable.
    }
  }();
}

class CupoXApp extends StatelessWidget {
  const CupoXApp({
    super.key,
    required this.sourceManager,
  });

  final SourceManager sourceManager;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CupO-X',
      debugShowCheckedModeBanner: false,
      theme: CupoTheme.build(),
      home: CupoShell(sourceManager: sourceManager),
    );
  }
}
