import 'dart:async';
import 'dart:convert';
import 'dart:io';

abstract class SerinusBenchmark {
  final int connections;
  final String name;
  final int threads;
  final Duration duration;

  SerinusBenchmark(
      {this.name = 'SerinusBenchmark',
      this.connections = 256,
      this.threads = 8,
      this.duration = const Duration(seconds: 10)});

  Future<void> setup();

  /// Waits until `http://127.0.0.1:3000/` responds so the load generator never
  /// races server startup and records `connectex` refused errors.
  Future<void> _waitUntilReady({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final deadline = DateTime.now().add(timeout);
    final client = HttpClient();
    try {
      while (DateTime.now().isBefore(deadline)) {
        try {
          final req = await client.getUrl(Uri.parse('http://127.0.0.1:3000/'));
          final res = await req.close();
          await res.drain<void>();
          if (res.statusCode < 500) return;
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }
    } finally {
      client.close(force: true);
    }
  }

  /// Runs an unrecorded warmup pass to eliminate Dart VM JIT cold-start skew
  /// before timed benchmark runs begin.
  Future<void> warmup({Duration duration = const Duration(seconds: 3)}) async {
    if (duration <= Duration.zero) return;
    await setup();
    await _waitUntilReady();
    print(
      'Warming up $name for ${duration.inSeconds}s ($connections connections)...',
    );
    try {
      final process = Platform.isWindows
          ? await Process.start('bombardier', [
              '-c',
              '$connections',
              '-d',
              '${duration.inSeconds}s',
              'http://127.0.0.1:3000/',
            ])
          : await Process.start('wrk', [
              '-t$threads',
              '-c$connections',
              '-d${duration.inSeconds}s',
              'http://127.0.0.1:3000/',
            ]);
      await Future.wait([
        process.stdout.drain<void>(),
        process.stderr.drain<void>(),
        process.exitCode,
      ]);
    } finally {
      await teardown();
    }
  }

  Future<Result?> measureWeb() async {
    await setup();
    await _waitUntilReady();
    print(
        "Running $name wrk with $threads threads, $connections connections, and ${duration.inSeconds}s duration");
    Result? result;
    if(Platform.isWindows){
      result = await _executeWinrkBenchmark();
    }else{
      result = await _executeWrkBenchmark();
    }
    await teardown();
    return result;
  }

  Future<Result> _executeWrkBenchmark() async {
    final process = await Process.start('wrk', [
      '-t$threads',
      '-c$connections',
      '-d${duration.inSeconds}s',
      '--latency',
      'http://127.0.0.1:3000/'
    ]);
    final outBuf = StringBuffer();
    await Future.wait([
      process.stdout.transform(utf8.decoder).forEach(outBuf.write),
      process.stderr.drain<void>(),
      process.exitCode,
    ]);
    return _parseWrkResult(outBuf.toString());
  }

  /// Parses a wrk latency token (`us`, `ms`, `s`, `m`) into milliseconds.
  static double _parseWrkLatencyMs(String raw) {
    final match = RegExp(r'^([0-9]+(?:\.[0-9]+)?)(us|ms|s|m)?$').firstMatch(raw.trim());
    if (match == null) return 0.0;
    final val = double.tryParse(match.group(1)!) ?? 0.0;
    return switch (match.group(2)) {
      'us' => val / 1000.0,
      'ms' => val,
      's' => val * 1000.0,
      'm' => val * 60000.0,
      _ => val,
    };
  }

  /// Parses a wrk count/rate token (`k`, `M`, `G`) into a plain number.
  static double _parseWrkScaledCount(String raw) {
    final match = RegExp(r'^([0-9]+(?:\.[0-9]+)?)([kMG])?$').firstMatch(raw.trim());
    if (match == null) return 0.0;
    final val = double.tryParse(match.group(1)!) ?? 0.0;
    return switch (match.group(2)) {
      'k' => val * 1000.0,
      'M' => val * 1000000.0,
      'G' => val * 1000000000.0,
      _ => val,
    };
  }

  Result _parseWrkResult(String stdout) {
    final lines = stdout.split('\n');
    final result = Result();
    for (var line in lines) {
      final segments = line
          .split(' ')
          .map((e) => e.trim())
          .where((element) => element.isNotEmpty)
          .toList();
      if (segments.isNotEmpty) {
        final segment = segments[0];
        if (segment.contains('Requests/sec:') && segments.length >= 2) {
          result.rps = double.tryParse(segments[1]) ?? result.rps;
        }
        if (segment.contains('Transfer/sec:') && segments.length >= 2) {
          result.transferRate = segments[1];
        }
        if (segment == 'Latency' &&
            segments.length >= 5 &&
            segments[1] != 'Distribution') {
          result.avgLatency = _parseWrkLatencyMs(segments[1]);
          result.stdevLatency = _parseWrkLatencyMs(segments[2]);
          result.maxLatency = _parseWrkLatencyMs(segments[3]);
          result.stdevPerc = double.tryParse(segments[4].replaceAll('%', '')) ?? 0.0;
        }
        if (segment == 'Req/Sec' && segments.length >= 5) {
          result.rpsAvg = _parseWrkScaledCount(segments[1]);
          result.rpdStdev = _parseWrkScaledCount(segments[2]);
          result.rpsMax = _parseWrkScaledCount(segments[3]);
          result.rpsPerc = double.tryParse(segments[4].replaceAll('%', '')) ?? 0.0;
        }
      }
    }
    return result;
  }

  Future<Result?> report() async {
    return await measureWeb();
  }

  Future<void> teardown();
  
  Future<Result?> _executeWinrkBenchmark() async {
    final process = await Process.start('bombardier', [
      '-c',
      '$connections',
      '-d',
      '${duration.inSeconds}s',
      'http://127.0.0.1:3000/',
    ]);
    Result? result;
    final resultMessage = StringBuffer();
    process.stdout.transform(utf8.decoder).listen((message) {
      resultMessage.writeln(message);
    });
    process.stderr.transform(utf8.decoder).listen((message) {
      print(message);
    });
    await process.exitCode;
    print(resultMessage);
    result = _parseWinrkResult(resultMessage.toString());
    return result;
  }

  Result _parseWinrkResult(String stdout) {
    final lines = stdout.split('\n');
    final result = Result();

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      final reqsMatch = RegExp(r'(Requests/sec|Reqs/sec):?\s+([0-9]+\.?[0-9]*)')
          .firstMatch(line);
      if (reqsMatch != null) {
        result.rps = double.tryParse(reqsMatch.group(2)!) ?? result.rps;
      }

      if (line.startsWith('Latency')) {
        final parts = line
            .split(RegExp(r'\s+'))
            .where((e) => e.isNotEmpty)
            .toList();
        // Expected: Latency  X  Y  Z
        if (parts.length >= 4) {
          result.avgLatency = _tryParseNumber(parts[1]);
          result.stdevLatency = _tryParseNumber(parts[2]);
          result.maxLatency = _tryParseNumber(parts[3]);
        }
      }

      if (line.startsWith('Requests:')) {
        final parts = line.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
        if (parts.length >= 2) {
          result.requests = int.tryParse(parts[1]) ?? result.requests;
        }
      }

      if (line.startsWith('transfered:') || line.startsWith('transferred:')) {
        final parts = line.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
        if (parts.length >= 2) {
          result.readSize = double.tryParse(parts[1]) ?? result.readSize;
          result.transferRate = result.readSize / duration.inSeconds / 1024 / 1024 > 1
              ? '${(result.readSize / duration.inSeconds / 1024 / 1024).toStringAsFixed(2)} MB/s'
              : '${(result.readSize / duration.inSeconds / 1024).toStringAsFixed(2)} KB/s';
        }
      }
    }

    return result;
  }

  double _tryParseNumber(String value) {
    return double.tryParse(value.replaceAll(RegExp(r'[^0-9\.-]'), '')) ?? 0;
  }
  
}

class Result {
  double minLatency = 0;
  double avgLatency = 0;
  double stdevLatency = 0;
  double maxLatency = 0;
  double stdevPerc = 0;
  double rpsAvg = 0;
  double rpsMax = 0;
  double rpdStdev = 0;
  double rpsPerc = 0;
  double latency50 = 0;
  double latency75 = 0;
  double latency90 = 0;
  double latency99 = 0;
  int requests = 0;
  double readSize = 0;
  double rps = 0;
  String transferRate = '0';

  Result();

  Map<String, dynamic> toJson() {
    return {
      'minLatency': minLatency,
      'avgLatency': avgLatency,
      'stdevLatency': stdevLatency,
      'maxLatency': maxLatency,
      'stdevPerc': stdevPerc,
      'rpsAvg': rpsAvg,
      'rpsMax': rpsMax,
      'rpdStdev': rpdStdev,
      'rpsPerc': rpsPerc,
      'latency50': latency50,
      'latency75': latency75,
      'latency90': latency90,
      'latency99': latency99,
      'requests': requests,
      'readSize': readSize,
      'rps': rps,
      'transferRate': transferRate,
    };
  }

  static Result fromJson(Map<String, dynamic> json) {
    final result = Result();
    result.minLatency = (json['minLatency'] ?? 0).toDouble();
    result.avgLatency = (json['avgLatency'] ?? 0).toDouble();
    result.stdevLatency = (json['stdevLatency'] ?? 0).toDouble();
    result.maxLatency = (json['maxLatency'] ?? 0).toDouble();
    result.stdevPerc = (json['stdevPerc'] ?? 0).toDouble();
    result.rpsAvg = (json['rpsAvg'] ?? 0).toDouble();
    result.rpsMax = (json['rpsMax'] ?? 0).toDouble();
    result.rpdStdev = (json['rpdStdev'] ?? 0).toDouble();
    result.rpsPerc = (json['rpsPerc'] ?? 0).toDouble();
    result.latency50 = (json['latency50'] ?? 0).toDouble();
    result.latency75 = (json['latency75'] ?? 0).toDouble();
    result.latency90 = (json['latency90'] ?? 0).toDouble();
    result.latency99 = (json['latency99'] ?? 0).toDouble();
    result.requests = (json['requests'] ?? 0).toInt();
    result.readSize = (json['readSize'] ?? 0).toDouble();
    result.rps = (json['rps'] ?? 0).toDouble();
    result.transferRate = json['transferRate']?.toString() ?? '0';
    return result;
  }

  @override
  String toString() {
    return 'Result{minLatency: $minLatency, avgLatency: $avgLatency, stdevLatency: $stdevLatency, maxLatency: $maxLatency, stdevPerc: $stdevPerc, rpsAvg: $rpsAvg, rpsMax: $rpsMax, rpdStdev: $rpdStdev, rpsPerc: $rpsPerc, latency50: $latency50, latency75: $latency75, latency90: $latency90, latency99: $latency99, requests: $requests, readSize: $readSize, rps: $rps, transferRate: $transferRate}';
  }
}
