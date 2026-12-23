import 'package:serinus/serinus.dart';

import 'events/events_module.dart';

/// Root module of the application.
///
/// In Serinus v3, `WebSocketGateway` providers are discovered and mounted
/// automatically without needing a separate `WsModule`.
final class AppModule extends Module {
  AppModule() : super(imports: [EventsModule()]);
}
