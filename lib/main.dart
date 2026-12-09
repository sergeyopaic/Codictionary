import 'package:flutter/widgets.dart';

import 'composition/app_config.dart';
import 'composition/app_dependencies.dart';
import 'composition/local_server.dart';
import 'presentation/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Opened from `dart tools/serve.dart`: data and Claude live on the
  // computer. Otherwise the app's own storage and the .env API keys.
  final useCases =
      await connectLocalServer() ??
      buildProductionUseCases(await AppConfig.load());
  // Read before the first frame so the saved theme applies without a flash.
  final settings = await useCases.loadSettings();
  runApp(CodictionaryApp(useCases: useCases, initialSettings: settings));
}
