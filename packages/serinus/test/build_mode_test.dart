import 'package:serinus/serinus.dart';
import 'package:test/test.dart';

void main() {
  group('Build mode constants', () {
    test('reports debug mode and non-release mode under JIT execution', () {
      expect(kReleaseMode, isFalse);
      expect(kProfileMode, isFalse);
      expect(kDebugMode, isTrue);
    });

    test('exposes compile-time constants usable in const expressions', () {
      const modes = [kReleaseMode, kProfileMode, kDebugMode];
      expect(modes.where((enabled) => enabled), hasLength(1));
    });
  });
}
