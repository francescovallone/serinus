import 'package:serinus/di.dart';
import 'package:test/test.dart';

abstract interface class UserRepo {
  String findName(int id);
}

final class PostgresUserRepo implements UserRepo, Disposable {
  final String dsn;
  bool disposed = false;

  PostgresUserRepo(this.dsn);

  @override
  String findName(int id) => 'pg:$dsn:user#$id';

  @override
  void dispose() {
    disposed = true;
  }
}

final class RequestTracker implements Disposable {
  static int disposedCount = 0;
  final int id;
  RequestTracker(this.id);

  @override
  void dispose() {
    disposedCount++;
  }
}

final class LegacyV2Service extends Provider {
  String ping() => 'pong';
}

final class _AsyncDb {
  final String name;
  const _AsyncDb(this.name);
}

final class _DynamicConfigModule extends DiModule {
  _DynamicConfigModule() : super(exports: [const Token<String>('dyn.val')]);

  @override
  Future<DynamicDiModule> configureAsync(DependencyRef ref) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return DynamicDiModule(
      providers: [
        Provider.value<String>('loaded-async', token: const Token<String>('dyn.val')),
      ],
    );
  }
}

void main() {
  group('serinus_di — Polymorphism, Tokens, Encapsulation & Lifetimes', () {
    test('polymorphic interface binding & Provider.alias work (fixing v2 ClassProvider)', () async {
      const dbUrl = Token<String>('db.url');
      final module = DiModule(
        providers: [
          Provider.value<String>('postgres://local', token: dbUrl),
          Provider.singleton<PostgresUserRepo>(
            (ref) => PostgresUserRepo(ref.readKey(dbUrl)),
          ),
          Provider.alias<UserRepo, PostgresUserRepo>(),
        ],
        exports: [UserRepo],
      );

      final container = DiContainer();
      final scope = await container.initialize(module);

      final repo = scope.read<UserRepo>();
      expect(repo, isA<PostgresUserRepo>());
      expect(repo.findName(7), 'pg:postgres://local:user#7');

      await container.dispose();
      expect((repo as PostgresUserRepo).disposed, isTrue);
    });

    test('strict module encapsulation & transitive module re-exports', () async {
      const secretToken = Token<String>('internal.secret');
      const publicToken = Token<String>('public.api');

      final leaf = DiModule(
        providers: [
          Provider.value<String>('hidden', token: secretToken),
          Provider.value<String>('visible', token: publicToken),
        ],
        exports: [publicToken],
      );

      // Barrel module transitively re-exports `leaf`!
      final barrel = DiModule(
        imports: [leaf],
        exports: [leaf],
      );

      final app = DiModule(imports: [barrel]);
      final container = DiContainer();
      final rootScope = await container.initialize(app);

      expect(rootScope.readKey(publicToken), 'visible');
      expect(
        () => rootScope.readKey(secretToken),
        throwsA(isA<ProviderNotFoundError>()),
      );
      await container.dispose();
    });

    test('distinct configured instances of same module class are NOT silently collapsed', () async {
      const primary = Token<String>('primary');
      const replica = Token<String>('replica');

      final dbPrimary = DiModule(
        providers: [Provider.value<String>('p-host', token: primary)],
        exports: [primary],
      );
      final dbReplica = DiModule(
        providers: [Provider.value<String>('r-host', token: replica)],
        exports: [replica],
      );

      final root = DiModule(imports: [dbPrimary, dbReplica]);
      final container = DiContainer();
      final scope = await container.initialize(root);

      expect(scope.readKey(primary), 'p-host');
      expect(scope.readKey(replica), 'r-host');
      await container.dispose();
    });

    test('async singletons, configureAsync dynamic modules, and legacy Provider subclasses', () async {
      final dynMod = _DynamicConfigModule();
      final root = DiModule(
        imports: [dynMod],
        providers: [
          LegacyV2Service(),
          Provider.asyncSingleton<_AsyncDb>((ref) async {
            final v = ref.readKey(const Token<String>('dyn.val'));
            return _AsyncDb('db:$v');
          }),
        ],
      );

      final container = DiContainer();
      final scope = await container.initialize(root);

      expect(scope.read<LegacyV2Service>().ping(), 'pong');
      expect(scope.read<_AsyncDb>().name, 'db:loaded-async');
      await container.dispose();
    });

    test('detects circular dependencies including direct self-cycles with full path', () async {
      const a = Token<int>('A');
      const b = Token<int>('B');

      final cycleMod = DiModule(
        providers: [
          Provider.singleton<int>((ref) => ref.readKey(b), token: a),
          Provider.singleton<int>((ref) => ref.readKey(a), token: b),
        ],
      );
      await expectLater(
        DiContainer().initialize(cycleMod),
        throwsA(
          isA<CircularDependencyError>().having(
            (e) => e.message,
            'message',
            allOf(contains('Token<int>(A)'), contains('Token<int>(B)')),
          ),
        ),
      );

      const self = Token<int>('SELF');
      final selfMod = DiModule(
        providers: [
          Provider.singleton<int>((ref) => ref.readKey(self), token: self),
        ],
      );
      await expectLater(
        DiContainer().initialize(selfMod),
        throwsA(isA<CircularDependencyError>()),
      );
    });

    test('RequestScope isolates scoped providers per request, disposes cleanly, and transient creates fresh instances', () async {
      RequestTracker.disposedCount = 0;
      var nextId = 0;
      var transientCount = 0;

      final mod = DiModule(
        providers: [
          Provider.scoped<RequestTracker>((_) => RequestTracker(++nextId)),
          Provider.transient<String>((_) => 't-${++transientCount}'),
        ],
      );

      final container = DiContainer();
      final scope = await container.initialize(mod);

      // Cannot read scoped provider from bootstrap singleton scope
      expect(
        () => scope.read<RequestTracker>(),
        throwsA(isA<ScopedProviderAccessError>()),
      );

      final req1 = scope.createRequestScope();
      final req2 = scope.createRequestScope();

      final t1a = req1.read<RequestTracker>();
      final t1b = req1.read<RequestTracker>();
      final t2 = req2.read<RequestTracker>();

      expect(identical(t1a, t1b), isTrue);
      expect(t1a.id, isNot(t2.id));

      // Transient creates fresh every time
      expect(req1.read<String>(), 't-1');
      expect(req1.read<String>(), 't-2');

      await req1.dispose();
      await req2.dispose();
      expect(RequestTracker.disposedCount, 2);
      await container.dispose();
    });

    test('asyncScoped deduplicates per request, asyncTransient & Disposable transients dispose cleanly', () async {
      final disposed = <String>[];
      var scopedBuilds = 0;
      var transientBuilds = 0;
      const reqIdToken = Token<String>('req.id');

      final mod = DiModule(
        providers: [
          provideAsyncScoped<String>(
            (ref) async {
              final id = ++scopedBuilds;
              final reqId = ref.readKey(reqIdToken);
              await Future<void>.delayed(const Duration(milliseconds: 5));
              return 'scoped#$id:$reqId';
            },
            onDispose: (v) => disposed.add('dispose:$v'),
          ),
          provideAsyncTransient<int>(
            (_) async {
              await Future<void>.delayed(const Duration(milliseconds: 1));
              return ++transientBuilds;
            },
            onDispose: (v) => disposed.add('asyncTransient#$v'),
          ),
          provideTransient<RequestTracker>(
            () => RequestTracker(++transientBuilds),
            onDispose: (t) => disposed.add('syncTransient#${t.id}'),
          ),
        ],
      );

      final container = DiContainer();
      final scope = await container.initialize(mod);

      // Scoped async provider not eagerly initialized at bootstrap
      expect(scopedBuilds, 0);
      await expectLater(
        scope.readAsync<String>(),
        throwsA(isA<ScopedProviderAccessError>()),
      );

      final req = scope.createRequestScope(locals: {reqIdToken: 'r1'});
      // Concurrent readAsync deduplicates to a single factory invocation
      final results = await Future.wait([
        req.readAsync<String>(),
        req.readAsync<String>(),
      ]);
      expect(results, ['scoped#1:r1', 'scoped#1:r1']);
      expect(scopedBuilds, 1);
      // Once resolved, sync read() returns the cached scoped instance
      expect(req.read<String>(), 'scoped#1:r1');

      // Async transient creates fresh instances every time
      expect(await req.readAsync<int>(), 1);
      expect(await req.readAsync<int>(), 2);

      // Sync disposable transient is tracked on RequestScope
      final t1 = req.read<RequestTracker>();
      final t2 = req.read<RequestTracker>();
      expect(identical(t1, t2), isFalse);

      await req.dispose();
      // Disposed in reverse creation order
      expect(disposed, [
        'syncTransient#${t2.id}',
        'syncTransient#${t1.id}',
        'asyncTransient#2',
        'asyncTransient#1',
        'dispose:scoped#1:r1',
      ]);

      // Request that ONLY resolves a Disposable transient still disposes it
      final transientOnlyReq = scope.createRequestScope();
      final t3 = transientOnlyReq.read<RequestTracker>();
      expect(transientOnlyReq.hasInstances, isTrue);
      await transientOnlyReq.dispose();
      expect(disposed.last, 'syncTransient#${t3.id}');

      await container.dispose();
    });

    test('ContainerOverrides replaces providers cleanly for testing', () async {
      const token = Token<String>('greeting');
      final mod = DiModule(
        providers: [Provider.value<String>('real', token: token)],
      );

      final overrides = ContainerOverrides()
        ..overrideValue<String>('mocked', token: token);

      final container = DiContainer(overrides: overrides);
      final scope = await container.initialize(mod);
      expect(scope.readKey(token), 'mocked');
      await container.dispose();
    });

    test('Zero-Zone synchronous stack inject() works with tear-off provide(), provideAsync((ref) async =>), cycles & runWithDi', () async {
      const dsnToken = Token<String>('dsn');
      final result = await runWithDi(
        providers: [
          provideValue(dsnToken, 'pg://sync-stack'),
          provide<UserRepo>(_ZoneInjectedRepo.new),
          provide(_ZoneInjectedService.new),
          provideAsync<_AsyncDb>((ref) async {
            final dsn = ref.readKey(dsnToken);
            return _AsyncDb('async:$dsn');
          }),
        ],
        (ref) => '${inject<_ZoneInjectedService>().greet(42)}|${ref.read<_AsyncDb>().name}',
      );
      expect(result, 'hi:pg://sync-stack:42|async:pg://sync-stack');

      // Calling inject() outside DI scope throws helpful DiError
      expect(() => inject<UserRepo>(), throwsA(isA<DiError>()));

      // Cycle detection works through sync stack inject()!
      final cyclic = DiModule(
        providers: [
          provide(_CycleA.new),
          provide(_CycleB.new),
        ],
      );
      await expectLater(
        DiContainer().initialize(cyclic),
        throwsA(isA<CircularDependencyError>()),
      );

      // Named feature modules imported in two places share ONE singleton scope!
      _SharedCounter.instances = 0;
      final root = DiModule(imports: [_SharedFeatureModule(), _SharedFeatureModule()]);
      final container = DiContainer();
      final scope = await container.initialize(root);
      expect(_SharedCounter.instances, 1);
      expect(scope.read<_SharedCounter>().id, 1);
      await container.dispose();
    });
  });
}

final class _ZoneInjectedRepo implements UserRepo {
  final String dsn = inject(const Token<String>('dsn'));

  @override
  String findName(int id) => '$dsn:$id';
}

final class _ZoneInjectedService {
  final UserRepo repo = inject();
  String greet(int id) => 'hi:${repo.findName(id)}';
}

final class _CycleA {
  final _CycleB b = inject();
}

final class _CycleB {
  final _CycleA a = inject();
}

final class _SharedCounter {
  static int instances = 0;
  final int id = ++instances;
}

final class _SharedFeatureModule extends DiModule {
  _SharedFeatureModule()
    : super(
        providers: [provide(_SharedCounter.new)],
        exports: [_SharedCounter],
      );
}
