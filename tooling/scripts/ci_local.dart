/// Runs on this machine the steps CI runs on a pull request.
///
/// Start it through `tool/ci_local.sh`, which puts the pinned Flutter on PATH
/// first:
///
/// ```
/// tool/ci_local.sh                    # every job a pull request runs
/// tool/ci_local.sh --job analyze      # one job (or a comma-separated list)
/// tool/ci_local.sh --docker           # only the jobs CI runs in a container
/// tool/ci_local.sh --update-goldens   # re-render the goldens in that container
/// tool/ci_local.sh --list             # what would run, and what stays in CI
/// tool/ci_local.sh --check            # the workflows and this file agree
/// ```
///
/// Nothing here repeats a command. The steps are read out of the workflow
/// files (and the composite actions they use) and run as they are, in their
/// order, with their `working-directory`, `env` and matrix. A job CI runs in a
/// `container:` runs here in the same image, through Docker, which is what
/// makes the goldens come out the same on a Mac as on the runner. Only the job
/// list below is written down, and `--check` (a CI step) fails when a
/// workflow gains a job, a step this cannot reproduce or a Flutter version
/// other than `.flutter-version`, so the two cannot drift apart unnoticed.
library;

import 'dart:async';
import 'dart:io';

import 'package:yaml/yaml.dart';

/// The workflows a pull request triggers, and each of their jobs: `null` runs
/// here, a string is why it stays in CI. Jobs run in this order, the quick
/// ones first, so a slip in formatting fails within a minute.
const _plan = <String, Map<String, String?>>{
  '.github/workflows/attribution.yml': {'check': null},
  '.github/workflows/ci.yaml': {
    'store-tooling': null,
    'analyze': null,
    'unit': null,
    'a11y': null,
    'widget': null,
    'web': null,
    'fork-pr': 'the fork subset of analyze and unit, which run here in full',
    'route-walk': 'drives the Linux desktop app under xvfb',
    'integration': 'needs Synapse in Docker and the Linux desktop app',
  },
  '.github/workflows/android_build.yml': {
    'build': 'a release Android build, only for Android or dependency changes',
  },
  '.github/workflows/perf.yml': {
    'frame-budgets':
        'profile-mode frame timings of the Linux desktop app under xvfb, '
        'only for changes to the perf tests',
  },
};

/// Actions a local run stands in for: the checkout is this tree (copied into
/// the container for a container job), and caches and uploads have no local
/// meaning — a golden failure leaves its images under `test/**/failures/`.
/// Local composite actions (`./.github/actions/…`) run step by step.
const _skipped = [
  'actions/checkout@',
  'actions/cache@',
  'actions/upload-artifact@',
];

/// Steps every job repeats on its fresh runner; one run of each is enough on
/// this machine's single tree.
const _once = {'flutter pub get', 'flutter config --enable-linux-desktop'};

/// Docker volumes that keep the container's Flutter clone and pub cache
/// between runs, as the Actions cache does in CI.
const _volumes = {
  'sennit-ci-flutter-sdks': '/root/.cache/flutter-sdks',
  'sennit-ci-pub-cache': '/root/.pub-cache',
};

final _expression = RegExp(r'\$\{\{\s*(.+?)\s*\}\}');

final String _root = Directory.current.path;

Future<void> main(List<String> args) async {
  final check = args.contains('--check');
  final list = args.contains('--list');
  final failFast = args.contains('--fail-fast');
  final updateGoldens = args.contains('--update-goldens');
  final dockerOnly = updateGoldens || args.contains('--docker');
  final jobFlag = args.indexOf('--job');
  final only = jobFlag >= 0 && jobFlag + 1 < args.length
      ? args[jobFlag + 1].split(',').toSet()
      : null;

  final pinned = File('.flutter-version').readAsStringSync().trim();
  final problems = _verify(pinned);
  if (problems.isNotEmpty) {
    for (final p in problems) {
      stderr.writeln('ci_local: $p');
    }
    stderr.writeln(
      'ci_local: the workflows and tooling/scripts/ci_local.dart disagree; '
      'update the plan there.',
    );
    exit(2);
  }
  if (check) {
    stdout.writeln('ci_local: plan matches the workflows (Flutter $pinned).');
    return;
  }
  if (only != null) {
    final known = {for (final jobs in _plan.values) ...jobs.keys};
    final unknown = only.difference(known);
    if (unknown.isNotEmpty) {
      stderr.writeln('ci_local: no such job: ${unknown.join(', ')}');
      exit(2);
    }
  }

  final github = _GitHub();
  final done = <String>{};
  final results = <String, String>{};
  for (final MapEntry(key: path, value: jobs) in _plan.entries) {
    final workflow = _load(path);
    for (final MapEntry(key: id, value: ciOnly) in jobs.entries) {
      if (only != null && !only.contains(id)) continue;
      final job = workflow['jobs'][id] as YamlMap;
      if (dockerOnly && job['container'] == null) continue;
      if (ciOnly != null) {
        results[id] = 'CI only: $ciOnly';
        continue;
      }
      for (final matrix in _matrices(job)) {
        final name = matrix.isEmpty
            ? id
            : '$id (${matrix.entries.map((e) => '${e.key} ${e.value}').join(', ')})';
        if (list) {
          results[name] = job['container'] == null ? 'runs' : 'runs in Docker';
          continue;
        }
        _banner(name);
        final failed = await _Run(
          workflow: workflow,
          job: job,
          matrix: matrix,
          github: github,
          done: done,
          updateGoldens: updateGoldens,
        ).run();
        results[name] = failed == null ? 'passed' : 'FAILED at "$failed"';
        if (failed != null && failFast) {
          _report(results);
          exit(1);
        }
      }
    }
  }
  _report(results);
  if (results.values.any((r) => r.startsWith('FAILED'))) exit(1);
}

/// Everything that would make a local run differ from CI's.
List<String> _verify(String pinned) {
  final problems = <String>[];
  final workflows =
      Directory('.github/workflows')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.yml') || f.path.endsWith('.yaml'))
          .map((f) => f.path)
          .toList()
        ..sort();

  for (final path in workflows) {
    final workflow = _load(path);
    final version = (workflow['env'] as YamlMap?)?['FLUTTER_VERSION'];
    if (version != null && '$version' != pinned) {
      problems.add('$path pins Flutter $version, .flutter-version $pinned');
    }
    final on = workflow['on'];
    final onPullRequest = on is YamlMap
        ? on.containsKey('pull_request')
        : on is YamlList
        ? on.contains('pull_request')
        : on == 'pull_request';
    if (onPullRequest && !_plan.containsKey(path)) {
      problems.add('$path runs on pull requests but is not in the plan');
    }
  }

  for (final MapEntry(key: path, value: planned) in _plan.entries) {
    if (!File(path).existsSync()) {
      problems.add('$path is in the plan but does not exist');
      continue;
    }
    final workflow = _load(path);
    final jobs = workflow['jobs'] as YamlMap;
    for (final id in jobs.keys) {
      if (!planned.containsKey(id)) {
        problems.add('$path: job "$id" is not in the plan');
      }
    }
    for (final MapEntry(key: id, value: ciOnly) in planned.entries) {
      if (!jobs.containsKey(id)) {
        problems.add('$path: planned job "$id" does not exist');
        continue;
      }
      if (ciOnly != null) continue;
      final job = jobs[id] as YamlMap;
      final container = job['container'];
      if (container != null &&
          (container is! String || !container.contains('@sha256:'))) {
        problems.add(
          '$path: job "$id" needs `container:` as one image pinned by digest',
        );
      }
      for (final matrix in _matrices(job)) {
        try {
          _Run(
            workflow: workflow,
            job: job,
            matrix: matrix,
            github: _GitHub(dryRun: true),
            done: {},
          ).walk((step, env) {});
        } on FormatException catch (e) {
          problems.add('$path: job "$id": ${e.message}');
        }
      }
    }
  }
  return problems;
}

/// One job, for one combination of its matrix.
class _Run {
  _Run({
    required this.workflow,
    required this.job,
    required this.matrix,
    required this.github,
    required this.done,
    this.updateGoldens = false,
  });

  final YamlMap workflow;
  final YamlMap job;
  final Map<String, Object> matrix;
  final _GitHub github;
  final Set<String> done;
  final bool updateGoldens;

  late final String? _image = job['container'] as String?;
  String? _container;
  List<StreamSubscription<ProcessSignal>> _signals = [];
  late final Directory _state = Directory.systemTemp.createTempSync('ci_local');

  /// Where the tree is, as a step sees it.
  String get _workspace => _image == null ? _root : '/w';

  /// Where the step's scratch files are, as a step sees it.
  String get _stateDir => _image == null ? _state.path : '/tmp/ci';

  /// Runs the job; returns the title of the step that failed, or null.
  Future<String?> run() async {
    File('${_state.path}/path').writeAsStringSync('');
    File('${_state.path}/env').writeAsStringSync('');
    final steps = <(_Step, Map<String, String>?)>[];
    walk((step, env) => steps.add((step, env)));
    final lock = _image == null ? null : await _lockContainers();
    try {
      if (_image != null) await _start();
      for (final (step, env) in steps) {
        if (env == null) {
          stdout.writeln('\n-- ${step.title}: skipped, ${github.missing}');
          continue;
        }
        // A container starts fresh, like a runner; the host's tree does not.
        if (_image == null &&
            _once.contains(step.run) &&
            !done.add('${step.dir}\n${step.run}')) {
          continue;
        }
        stdout.writeln('\n-- ${step.title}');
        if (await _exec(step, env) != 0) return step.title;
      }
      return null;
    } finally {
      if (_container != null) await _stop();
      _state.deleteSync(recursive: true);
      lock?.closeSync();
    }
  }

  /// Calls [visit] with each step that runs, in order, and its environment —
  /// null when a value it needs does not exist here. Throws a
  /// [FormatException] on anything it cannot reproduce.
  void walk(void Function(_Step step, Map<String, String>? env) visit) {
    final base = <String, String>{};
    for (final scope in [workflow['env'], job['env']]) {
      if (scope is! YamlMap) continue;
      for (final MapEntry(:key, :value) in scope.entries) {
        base['$key'] = _expand('$value', base, const {}, 'env') ?? '';
      }
    }
    for (final step in (job['steps'] as YamlList).cast<YamlMap>()) {
      _visit(step, base, const {}, null, visit);
    }
  }

  void _visit(
    YamlMap step,
    Map<String, String> base,
    Map<String, String> inputs,
    String? action,
    void Function(_Step step, Map<String, String>? env) visit,
  ) {
    final title = _title(step);
    final where = action == null ? 'step "$title"' : '$action, step "$title"';
    if (!_condition(step['if'], where)) return;

    final uses = step['uses'] as String?;
    if (uses != null) {
      if (_skipped.any(uses.startsWith)) return;
      if (!uses.startsWith('./')) {
        throw FormatException('$where: unknown action $uses');
      }
      final definition = _load('$uses/action.yml');
      final runs = definition['runs'] as YamlMap;
      if (runs['using'] != 'composite') {
        throw FormatException('$uses: only composite actions run locally');
      }
      final given = <String, String>{
        for (final MapEntry(:key, :value) in _map(definition['inputs']).entries)
          if ((value as YamlMap)['default'] != null)
            '$key': '${value['default']}',
        for (final MapEntry(:key, :value) in _map(step['with']).entries)
          '$key': _expand('$value', base, inputs, where) ?? '',
      };
      for (final inner in (runs['steps'] as YamlList).cast<YamlMap>()) {
        _visit(inner, base, given, uses, visit);
      }
      return;
    }

    final shell = step['shell'];
    if (shell != null && shell != 'bash') {
      throw FormatException('$where: shell $shell');
    }
    var run = _expand('${step['run']}'.trim(), base, inputs, where);
    if (run == null) throw FormatException('$where: no value for its command');
    if (updateGoldens && run.startsWith('flutter test')) {
      run = '$run --update-goldens';
    }
    final env = {...base};
    var complete = true;
    for (final MapEntry(:key, :value) in _map(step['env']).entries) {
      final expanded = _expand('$value', base, inputs, where);
      if (expanded == null) complete = false;
      env['$key'] = expanded ?? '';
    }
    visit(
      _Step(
        title: step['name'] == null ? run.split('\n').first : title,
        run: run,
        dir: step['working-directory'] as String?,
        // GitHub runs `run` with `bash -e`, and `shell: bash` adds pipefail.
        flags: shell == null ? '-e' : '-eo pipefail',
      ),
      complete ? env : null,
    );
  }

  /// Whether a step's `if:` holds on a local pull request run.
  bool _condition(Object? condition, String where) {
    if (condition == null) return true;
    final text = '$condition'.trim();
    // Post-mortem steps: uploads and logs on failure, teardown always.
    if (text.contains('failure()') || text.contains('always()')) return false;
    if (text == "github.event_name == 'pull_request'") return true;
    final match = RegExp(r'^matrix\.(\w+) == (\S+)$').firstMatch(text);
    if (match != null) return '${matrix[match[1]]}' == match[2];
    throw FormatException('$where: cannot evaluate `if: $text` locally');
  }

  /// [text] with its `${{ }}` expressions filled in, or null when one has no
  /// value here (a pull request body before the pull request exists).
  String? _expand(
    String text,
    Map<String, String> env,
    Map<String, String> inputs,
    String where,
  ) {
    String need(String? value, String expression) =>
        value ?? (throw FormatException('$where: no value for $expression'));
    var missing = false;
    final out = text.replaceAllMapped(_expression, (m) {
      final expression = m[1]!;
      final String? value;
      if (expression.startsWith('matrix.')) {
        value = need(matrix[expression.substring(7)]?.toString(), m[0]!);
      } else if (expression.startsWith('env.')) {
        value = need(env[expression.substring(4)], m[0]!);
      } else if (expression.startsWith('inputs.')) {
        value = need(inputs[expression.substring(7)], m[0]!);
      } else if (expression == 'github.workspace') {
        value = _workspace;
      } else {
        value = github.resolve(expression, where);
      }
      if (value == null) missing = true;
      return value ?? '';
    });
    return missing ? null : out;
  }

  /// Runs [step] with [env] on this machine or in the job's container.
  Future<int> _exec(_Step step, Map<String, String> env) async {
    String quote(String s) => "'${s.replaceAll("'", r"'\''")}'";
    final dir = step.dir == null ? _workspace : '$_workspace/${step.dir}';
    // What the runner does around every step: GITHUB_PATH and GITHUB_ENV
    // carry what earlier steps (setup-flutter) added.
    final prelude = [
      for (final MapEntry(:key, :value) in env.entries)
        'export $key=${quote(value)}',
      'export CI_LOCAL=1 GITHUB_WORKSPACE=${quote(_workspace)}',
      'export GITHUB_PATH=$_stateDir/path GITHUB_ENV=$_stateDir/env',
      r'while IFS= read -r p; do [ -n "$p" ] && PATH="$p:$PATH"; done < "$GITHUB_PATH"',
      r'set -a; . "$GITHUB_ENV"; set +a',
      'cd ${quote(dir)}',
      'exec bash --noprofile --norc ${step.flags} $_stateDir/step.sh',
    ].join('\n');
    File('${_state.path}/prelude.sh').writeAsStringSync(prelude);
    File('${_state.path}/step.sh').writeAsStringSync(step.run);

    final container = _container;
    if (container == null) {
      return _inherit('bash', [
        '--noprofile',
        '--norc',
        '${_state.path}/prelude.sh',
      ]);
    }
    for (final name in ['prelude.sh', 'step.sh']) {
      await _docker(['cp', '${_state.path}/$name', '$container:/tmp/ci/$name']);
    }
    return _inherit('docker', [
      'exec',
      container,
      'bash',
      '--noprofile',
      '--norc',
      '/tmp/ci/prelude.sh',
    ]);
  }

  /// Starts the job's container and copies the tree into it, as the runner's
  /// checkout would: tracked files and new ones, never ignored build output.
  Future<void> _start() async {
    final platform = '${job['runs-on']}'.contains('arm')
        ? 'linux/arm64'
        : 'linux/amd64';
    final name = 'ci-local-$pid-${DateTime.now().millisecondsSinceEpoch}';
    final started = await Process.run('docker', [
      'run',
      '-d',
      '--rm',
      '--name',
      name,
      '--platform',
      platform,
      for (final MapEntry(:key, :value) in _volumes.entries) ...[
        '-v',
        '$key:$value',
      ],
      _image!,
      'sleep',
      'infinity',
    ]);
    if (started.exitCode != 0) {
      stderr.writeln(
        'ci_local: CI runs this job in $_image, so it runs in Docker here '
        'too, and Docker could not start it. Is Docker (or OrbStack) '
        'running?\n${started.stderr}',
      );
      exit(1);
    }
    _container = name;
    // An interrupted run must not leave its container behind.
    _signals = [
      for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm])
        signal.watch().listen((_) async {
          await _stop();
          exit(130);
        }),
    ];
    await _docker([
      'exec',
      name,
      'sh',
      '-c',
      'mkdir -p /w /tmp/ci && : > /tmp/ci/path && : > /tmp/ci/env',
    ]);

    final files =
        '${Process.runSync('git', ['ls-files', '-z', '-co', '--exclude-standard']).stdout}'
            .split('\x00')
            .where((f) => f.isNotEmpty && File(f).existsSync());
    final list = File('${_state.path}/files')
      ..writeAsStringSync(files.join('\x00'));
    await _pipe(
      [
        'tar',
        if (Platform.isMacOS) ...['--no-xattrs', '--no-mac-metadata'],
        '--null',
        '-T',
        list.path,
        '-cf',
        '-',
      ],
      ['docker', 'exec', '-i', name, 'tar', '-xf', '-', '-C', '/w'],
    );
    // The runner's checkout is a repository one commit deep, and tests read
    // it (build_info.sh asks git for the commit). The same, made here.
    final head = _git(['rev-parse', 'HEAD']);
    if (head != null) {
      final repo = '${_state.path}/repo';
      final common = Directory(
        _git(['rev-parse', '--git-common-dir'])!,
      ).absolute.path;
      for (final args in [
        ['init', '-q', repo],
        [
          '-C',
          repo,
          'fetch',
          '-q',
          '--depth',
          '1',
          '--upload-pack',
          'git -c uploadpack.allowAnySHA1InWant=true upload-pack',
          common,
          head,
        ],
        ['-C', repo, 'update-ref', '--no-deref', 'HEAD', head],
        ['-C', repo, 'read-tree', 'HEAD'],
      ]) {
        if (_git(args) == null) throw StateError('git ${args.join(' ')}');
      }
      await _pipe(
        [
          'tar',
          if (Platform.isMacOS) ...['--no-xattrs', '--no-mac-metadata'],
          '-C',
          repo,
          '-cf',
          '-',
          '.git',
        ],
        ['docker', 'exec', '-i', name, 'tar', '-xf', '-', '-C', '/w'],
      );
    }
    // Marks the copy's time: a png newer than this was written by a test.
    await _docker(['exec', name, 'touch', '/tmp/ci/stamp']);
  }

  /// Brings the golden failures (and, with `--update-goldens`, the new
  /// goldens) back into the tree, then removes the container.
  Future<void> _stop() async {
    final name = _container!;
    _container = null;
    for (final subscription in _signals) {
      await subscription.cancel();
    }
    try {
      await _pipe(
        [
          'docker',
          'exec',
          name,
          'sh',
          '-c',
          'cd /w && { '
              'find . -path ./.dart_tool -prune -o -type d -name failures -print; '
              'find . -path ./.dart_tool -prune -o -path "*/goldens/*.png" '
              '-newer /tmp/ci/stamp -print; } | tar -cf - -T -',
        ],
        ['tar', '-xf', '-', '-C', _root],
      );
    } finally {
      await Process.run('docker', ['rm', '-f', name]);
    }
  }
}

class _Step {
  _Step({
    required this.title,
    required this.run,
    required this.dir,
    required this.flags,
  });

  final String title;
  final String run;
  final String? dir;
  final String flags;
}

/// What the `github` context means on this machine.
class _GitHub {
  _GitHub({this.dryRun = false});

  final bool dryRun;
  String? missing;

  static const _base =
      "github.event_name == 'pull_request' && "
      'github.event.pull_request.base.sha || github.event.before';
  static const _head =
      "github.event_name == 'pull_request' && "
      'github.event.pull_request.head.sha || github.sha';

  late final String? _headSha = _git(['rev-parse', 'HEAD']);
  late final String? _baseSha =
      _git(['merge-base', 'HEAD', 'origin/main']) ?? _headSha;
  late final String? _body = _pullRequestBody();

  String? resolve(String expression, String where) {
    switch (expression) {
      case _base:
        return dryRun ? '' : _baseSha;
      case _head:
        return dryRun ? '' : _headSha;
      case 'github.event.pull_request.body':
        if (dryRun) return '';
        if (_body == null) missing = 'no open pull request for this branch';
        return _body;
    }
    throw FormatException('$where: no local value for \${{ $expression }}');
  }

  /// The open pull request's body, through `gh`, when there is one.
  String? _pullRequestBody() {
    final branch =
        Platform.environment['CI_LOCAL_BRANCH'] ??
        _git(['rev-parse', '--abbrev-ref', 'HEAD']);
    if (branch == null || branch == 'HEAD') return null;
    try {
      final result = Process.runSync('gh', [
        'pr',
        'view',
        branch,
        '--json',
        'body,state',
        '--jq',
        'select(.state == "OPEN") | .body',
      ]);
      if (result.exitCode != 0) return null;
      final body = '${result.stdout}';
      return body.isEmpty ? null : body;
    } on ProcessException {
      return null; // No gh on this machine.
    }
  }
}

String? _git(List<String> args) {
  final result = Process.runSync('git', args);
  return result.exitCode == 0 ? '${result.stdout}'.trim() : null;
}

Future<int> _inherit(String executable, List<String> args) async {
  final process = await Process.start(
    executable,
    args,
    mode: ProcessStartMode.inheritStdio,
  );
  return process.exitCode;
}

Future<void> _docker(List<String> args) async {
  final result = await Process.run('docker', args);
  if (result.exitCode != 0) {
    throw StateError('docker ${args.join(' ')}: ${result.stderr}');
  }
}

/// One container job at a time on this machine, across every worktree.
///
/// The containers share the Flutter clone in [_volumes], and every `flutter`
/// call rewrites `bin/cache/engine.stamp` through a file named after its
/// pid. Processes in two containers get the same pids, so two runs at once
/// moved each other's file away and failed in setup-flutter. Closing the
/// returned file releases the lock; so does the process ending.
Future<RandomAccessFile> _lockContainers() async {
  final path = '${Platform.environment['HOME']}/.cache/sennit-ci-local.lock';
  final file = await (File(
    path,
  )..createSync(recursive: true)).open(mode: FileMode.append);
  try {
    await file.lock(FileLock.exclusive);
  } on FileSystemException {
    stdout.writeln(
      'ci_local: another tool/ci_local.sh is running a container job; '
      'waiting for it to finish.',
    );
    await file.lock(FileLock.blockingExclusive);
  }
  return file;
}

/// `from | to`, both checked. No AppleDouble `._` files from macOS tar.
Future<void> _pipe(List<String> from, List<String> to) async {
  final source = await Process.start(
    from.first,
    from.skip(1).toList(),
    environment: {'COPYFILE_DISABLE': '1'},
  );
  final sink = await Process.start(to.first, to.skip(1).toList());
  source.stderr.listen(stderr.add);
  sink.stderr.listen(stderr.add);
  await source.stdout.pipe(sink.stdin);
  final codes = await Future.wait([source.exitCode, sink.exitCode]);
  if (codes.any((c) => c != 0)) {
    throw StateError('${from.join(' ')} | ${to.join(' ')} failed');
  }
}

YamlMap _load(String path) =>
    loadYaml(File(path).readAsStringSync()) as YamlMap;

YamlMap _map(Object? node) => node is YamlMap ? node : YamlMap();

/// Every combination of [job]'s matrix, or a single empty one.
List<Map<String, Object>> _matrices(YamlMap job) {
  final matrix = (job['strategy'] as YamlMap?)?['matrix'] as YamlMap?;
  if (matrix == null) return [{}];
  var out = <Map<String, Object>>[{}];
  for (final MapEntry(:key, :value) in matrix.entries) {
    if (value is! YamlList) throw FormatException('matrix.$key is not a list');
    out = [
      for (final partial in out)
        for (final v in value) {...partial, '$key': v as Object},
    ];
  }
  return out;
}

String _title(YamlMap step) =>
    '${step['name'] ?? step['run'] ?? step['uses']}'.split('\n').first;

void _banner(String name) {
  final rule = '=' * (60 - name.length).clamp(4, 60).toInt();
  stdout.writeln('\n==== $name $rule');
}

void _report(Map<String, String> results) {
  stdout.writeln('\n==== summary ${'=' * 52}');
  for (final MapEntry(:key, :value) in results.entries) {
    stdout.writeln('  ${key.padRight(22)} $value');
  }
}
