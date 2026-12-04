import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/upload_handover_api.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/background/UploadHandover.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.background', includeErrorClass: false),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
@HostApi()
abstract class UploadHandoverApi {
  bool start(String title, String body);

  void update(String title, String body, int? progressPercent);

  void stop();
}
