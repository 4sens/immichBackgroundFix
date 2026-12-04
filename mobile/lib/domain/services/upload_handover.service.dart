import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/platform/upload_handover_api.g.dart';
import 'package:logging/logging.dart';

class UploadHandoverService {
  final UploadHandoverApi _hostApi;
  final _logger = Logger('UploadHandoverService');

  UploadHandoverService(this._hostApi);

  Future<bool> start({required String title, required String body}) async {
    if (!CurrentPlatform.isAndroid) {
      return false;
    }

    try {
      return await _hostApi.start(title, body);
    } catch (error, stack) {
      _logger.warning("Failed to start the upload foreground service", error, stack);
      return false;
    }
  }

  Future<void> update({required String title, required String body, int? progressPercent}) async {
    try {
      await _hostApi.update(title, body, progressPercent);
    } catch (error, stack) {
      _logger.warning("Failed to update the upload foreground service", error, stack);
    }
  }

  Future<void> stop() async {
    try {
      await _hostApi.stop();
    } catch (error, stack) {
      _logger.warning("Failed to stop the upload foreground service", error, stack);
    }
  }
}
