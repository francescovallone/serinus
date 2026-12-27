import 'dart:async';

/// Optional lifecycle hook implemented by any provider or module to run logic
/// once all providers in the container have been initialized.
abstract mixin class OnApplicationInit {
  FutureOr<void> onApplicationInit();
}

/// Optional lifecycle hook invoked after routes and modules are ready, right
/// before the server begins accepting requests.
abstract mixin class OnApplicationBootstrap {
  FutureOr<void> onApplicationBootstrap();
}

/// Optional lifecycle hook invoked right AFTER the server engine starts
/// listening and accepting requests.
abstract mixin class OnApplicationReady {
  FutureOr<void> onApplicationReady();
}

/// Optional lifecycle hook invoked during graceful application shutdown (in
/// reverse initialization order).
abstract mixin class OnApplicationShutdown {
  FutureOr<void> onApplicationShutdown();
}

/// Resource disposal interface automatically invoked by `serinus_di` when a
/// [RequestScope] ends (for `provideScoped` / `provideTransient`) or when the
/// [DiContainer] shuts down (for singletons).
abstract interface class Disposable {
  FutureOr<void> dispose();
}
