// Copyright 2026. Apache License 2.0.

/// Compares dart_pdfjs with upstream pdf.js in the same headless Chrome, on
/// the same PDFs (see bench_config.js and the README).
///
/// Requirements: a pdf.js checkout in `referencia/pdf.js-master` with its
/// generic build (`npx gulp generic`), and Google Chrome (`CHROME` overrides
/// its path).
///
/// ```shell
/// dart run tool/benchmark/run.dart
/// ```
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _timeout = Duration(minutes: 10);

Future<void> main(List<String> args) async {
  final root = Directory.current;
  if (!File('${root.path}/pubspec.yaml').existsSync() ||
      !Directory('${root.path}/referencia/pdf.js-master/build/generic')
          .existsSync()) {
    stderr.writeln('Run from the repository root, with the generic build of '
        'pdf.js in referencia/pdf.js-master/build/generic.');
    exitCode = 2;
    return;
  }
  for (final (source, output) in [
    ('tool/benchmark/dart_bench.dart', 'build/benchmark/dart_bench.js'),
    ('tool/benchmark/dart_worker.dart', 'build/benchmark/dart_worker.js'),
  ]) {
    stdout.writeln('Compiling $source (dart2js -O2)...');
    final result = await Process.run(
      Platform.resolvedExecutable,
      ['compile', 'js', '-O2', source, '-o', output],
    );
    if (result.exitCode != 0) {
      stderr.write(result.stdout);
      stderr.write(result.stderr);
      exitCode = 1;
      return;
    }
  }

  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) => _serve(root, request));
  final base = 'http://127.0.0.1:${server.port}';
  try {
    stdout.writeln('Running upstream pdf.js...');
    final upstream = await _runPage('$base/tool/benchmark/upstream.html');
    stdout.writeln('Running dart_pdfjs...');
    final dart = await _runPage('$base/tool/benchmark/dart.html');
    _printComparison(upstream, dart);
  } finally {
    await server.close(force: true);
  }
}

Future<void> _serve(Directory root, HttpRequest request) async {
  final path = Uri.decodeComponent(request.uri.path);
  final file = File('${root.path}$path');
  if (path.contains('..') || !file.existsSync()) {
    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
    return;
  }
  final type = switch (path.split('.').last) {
    'html' => 'text/html; charset=utf-8',
    'js' || 'mjs' => 'text/javascript',
    'pdf' => 'application/pdf',
    'wasm' => 'application/wasm',
    _ => 'application/octet-stream',
  };
  request.response.headers.set(HttpHeaders.contentTypeHeader, type);
  await request.response.addStream(file.openRead());
  await request.response.close();
}

/// Opens [url] in headless Chrome (DevTools protocol), waits for
/// `document.title == "done"` and returns `window.__benchResult`.
Future<Map<String, dynamic>> _runPage(String url) async {
  final chromePath = Platform.environment['CHROME'] ??
      (Platform.isMacOS
          ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
          : 'google-chrome');
  final profile = Directory.systemTemp.createTempSync('pdfjs_bench');
  final chrome = await Process.start(chromePath, [
    '--headless=new',
    '--remote-debugging-port=0',
    '--no-first-run',
    '--user-data-dir=${profile.path}',
    'about:blank',
  ]);
  final devtools = Completer<String>();
  chrome.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(
    (line) {
      final match =
          RegExp(r'DevTools listening on (ws://\S+)').firstMatch(line);
      if (match != null && !devtools.isCompleted) {
        devtools.complete(match.group(1));
      }
    },
  );
  chrome.stdout.drain<void>();
  final client = HttpClient();
  try {
    final browserUrl = Uri.parse(await devtools.future.timeout(_timeout));
    final request = await client.getUrl(
      browserUrl.replace(scheme: 'http', path: '/json'),
    );
    final targets = jsonDecode(
      await (await request.close()).transform(utf8.decoder).join(),
    ) as List<dynamic>;
    final page = targets.firstWhere((target) => target['type'] == 'page');
    final socket =
        await WebSocket.connect(page['webSocketDebuggerUrl'] as String);
    var id = 0;
    final pending = <int, Completer<Map<String, dynamic>>>{};
    socket.listen((raw) {
      final message = jsonDecode(raw as String) as Map<String, dynamic>;
      pending.remove(message['id'])?.complete(message);
    });
    Future<Object?> send(String method, [Map<String, Object?>? params]) {
      final completer = Completer<Map<String, dynamic>>();
      pending[++id] = completer;
      socket.add(jsonEncode({'id': id, 'method': method, 'params': params}));
      return completer.future.then((m) => m['result']);
    }

    Future<Object?> evaluate(String expression) async {
      final result = await send('Runtime.evaluate',
          {'expression': expression, 'returnByValue': true}) as Map;
      return (result['result'] as Map)['value'];
    }

    await send('Page.navigate', {'url': url});
    final stopwatch = Stopwatch()..start();
    while (await evaluate('document.title') != 'done') {
      if (stopwatch.elapsed > _timeout) {
        throw TimeoutException('The benchmark did not finish: $url');
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    final result = await evaluate('window.__benchResult') as String;
    await socket.close();
    return jsonDecode(result) as Map<String, dynamic>;
  } finally {
    client.close(force: true);
    chrome.kill();
    await chrome.exitCode;
    try {
      profile.deleteSync(recursive: true);
    } on FileSystemException {
      // Chrome may still hold files.
    }
  }
}

double _median(List<double> values) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle]
      : (sorted[middle - 1] + sorted[middle]) / 2;
}

/// Prints the warm times (median of the runs after the first one).
void _printComparison(
    Map<String, dynamic> upstream, Map<String, dynamic> dart) {
  double warm(List<dynamic> runs, String key) {
    final ok = runs.where((run) => (run as Map)['error'] == null).toList();
    final rest = ok.length > 1 ? ok.sublist(1) : ok;
    return _median([for (final run in rest) ((run as Map)[key] as num) * 1.0]);
  }

  String ratio(double a, double b) =>
      a < 0.5 ? '-' : (b / a).toStringAsFixed(2);
  stdout.writeln();
  stdout.writeln('${'PDF'.padRight(24)} pages  upstream ms  dart ms  ratio'
      '  load/render/text ratio');
  var totalUpstream = 0.0, totalDart = 0.0;
  final upResults = upstream['results'] as List;
  final dartResults = dart['results'] as List;
  for (var i = 0; i < upResults.length; i++) {
    final u = upResults[i] as Map;
    final d = dartResults[i] as Map;
    final name = (u['url'] as String).split('/').last;
    final uRuns = u['runs'] as List, dRuns = d['runs'] as List;
    final errors =
        [...uRuns, ...dRuns].where((r) => (r as Map)['error'] != null);
    if (errors.isNotEmpty) {
      stdout.writeln('$name: ERROR ${(errors.first as Map)['error']}');
      continue;
    }
    final parts = <String>[];
    var up = 0.0, da = 0.0;
    for (final key in ['load', 'render', 'text']) {
      final a = warm(uRuns, key), b = warm(dRuns, key);
      up += a;
      da += b;
      parts.add(ratio(a, b));
    }
    totalUpstream += up;
    totalDart += da;
    final pages = (uRuns.first as Map)['pages'];
    stdout.writeln('${name.padRight(24)} ${'$pages'.padLeft(5)}  '
        '${up.toStringAsFixed(0).padLeft(11)}  ${da.toStringAsFixed(0).padLeft(7)}'
        '  ${(da / up).toStringAsFixed(2).padLeft(5)}  ${parts.join('/')}');
    final upChars = (uRuns.first as Map)['chars'];
    final dartChars = (dRuns.first as Map)['chars'];
    if (upChars != dartChars) {
      stdout
          .writeln('  ! extracted text differs: $upChars vs $dartChars chars');
    }
  }
  stdout.writeln('${'TOTAL'.padRight(24)}        '
      '${totalUpstream.toStringAsFixed(0).padLeft(11)}  '
      '${totalDart.toStringAsFixed(0).padLeft(7)}  '
      '${(totalDart / totalUpstream).toStringAsFixed(2).padLeft(5)}');
}
