import 'package:serinus/serinus.dart';

import 'events_gateway.dart';

final class EventsModule extends Module {
  EventsModule() : super(providers: [provide(EventsGateway.new)]);
}
