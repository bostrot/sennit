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
/// A step passed only when it ran to its end with code 0, and says so in a
/// file: a `docker exec` that is stopped by a signal exits 0 while its command
/// runs on. A stopped run fails, and only a run that got through everything
/// records its commit as passed.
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
import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

/// The workflows a pull request triggers, and each of their jobs: `null` runs
/// here, a string is why it stays in CI. Jobs run in this order, the quick
/// ones first, so a slip in formatting fails within a minute.
const _plan = <String, Map<String, String?>>{
  '.github/workflows/attribution.yml': {'check': null},
  '.github/workflows/ci.yaml': {
    'store-tooling': null,
    'relay': null,
    'analyze': null,
    'unit': null,
    'a11y': null,
    'widget': null,
    'web': null,
    'fork-pr': 'the fork subset of analyze and unit, which run here in full',
    'route-walk': 'drives the Linux desktop app under xvfb',
    'integration': 'needs Synapse in Docker and the Linux desktop app',
  },
  '.github/workflows/selfhost.yml': {'setup': null},
  '.github/workflows/simplex_bridge.yml': {
    'simplex-unit': null,
    'simplex-e2e': null,
  },
  '.github/workflows/android_build.yml': {
    'build': 'a release Android build, only for Android or dependency changes',
  },
  '.github/workflows/linux_build.yml': {
    'build':
        'a release build of the Linux app, only for Linux or dependency '
        'changes',
  },
  '.github/workflows/speech_windows.yml': {
    'test': 'builds the speech runtime with Visual Studio, on Windows',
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

/// How many container jobs run at once on this machine, across every
/// worktree, and what each container may use. The Docker VM is shared with
/// everything else on the Mac, so a run takes a slot beyond the first only
/// while the VM has another container's worth of memory free.
final _slots =
    (int.tryParse(Platform.environment['SENNIT_CI_LOCAL_SLOTS'] ?? '') ?? 3)
        .clamp(1, 64);
final _cpus = Platform.environment['SENNIT_CI_LOCAL_CPUS'] ?? '6';
final _memory = Platform.environment['SENNIT_CI_LOCAL_MEMORY'] ?? '5g';

/// How long one step may take before it counts as hung and is stopped. Wide
/// on purpose: the slowest whole job here takes CI 16 minutes, and this
/// machine may be busy with other work.
final _stepLimit = Duration(
  minutes:
      (int.tryParse(
                Platform.environment['SENNIT_CI_LOCAL_STEP_MINUTES'] ?? '',
              ) ??
              90)
          .clamp(1, 24 * 60),
);

/// Test processes per `flutter test` in a container: one per CPU it may use.
final _concurrency = (double.tryParse(_cpus) ?? 6).ceil().clamp(1, 64);

/// The composite action that clones Flutter into the shared volume.
const _setupFlutter = './.github/actions/setup-flutter';

final _expression = RegExp(r'\$\{\{\s*(.+?)\s*\}\}');

final String _root = Directory.current.path;

/// The signal that stopped this run, once one has.
ProcessSignal? _stoppedBy;

/// The container this run has up, and the `docker run` that starts it.
String? _upContainer;
Future<ProcessResult>? _starting;

/// Labels naming the run a container belongs to, so that a later run can tell
/// whether that run is gone (`kill -9` leaves no chance to clean up).
const _pidLabel = 'sennit.ci-local.pid';
const _startLabel = 'sennit.ci-local.start';
const _hostLabel = 'sennit.ci-local.host';

Future<void> main(List<String> args) async {
  // Success is said at the very end, never by falling out of here.
  exitCode = 1;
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
    exitCode = 0;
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

  // Every part is listed from the start, so that one which never ran shows.
  final results = <String, String>{};
  final parts = <(String, YamlMap, YamlMap, Map<String, Object>)>[];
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
        results[name] = 'not run';
        parts.add((name, workflow, job, matrix));
      }
    }
  }
  if (list) {
    _report(results);
    exitCode = 0;
    return;
  }

  // Only a run of everything, on a clean tree that stayed as it was, counts.
  final commit = args.isEmpty || (args.length == 1 && failFast)
      ? _cleanHead()
      : null;
  final signals = _watchSignals(results);
  if (parts.any((p) => p.$3['container'] != null)) await _removeLeftovers();

  final github = _GitHub();
  final done = <String>{};
  for (final (name, workflow, job, matrix) in parts) {
    await _unlessStopped();
    _banner(name);
    results[name] = 'did not finish';
    final failed = await _Run(
      workflow: workflow,
      job: job,
      matrix: matrix,
      github: github,
      done: done,
      updateGoldens: updateGoldens,
    ).run();
    await _unlessStopped();
    results[name] = failed == null ? 'passed' : 'FAILED at "$failed"';
    if (failed != null && failFast) break;
  }

  // A signal that arrived together with the last step's end is seen first.
  await Future<void>.delayed(const Duration(milliseconds: 200));
  await _unlessStopped();
  _report(results);
  final passed = results.values.every(
    (r) => r == 'passed' || r.startsWith('CI only'),
  );
  if (passed && commit != null && _cleanHead() == commit) _record(commit);
  for (final subscription in signals) {
    await subscription.cancel();
  }
  exitCode = passed ? 0 : 1;
}

/// The commit checked out, when the tree has nothing on top of it.
String? _cleanHead() =>
    _git(['status', '--porcelain']) == '' ? _git(['rev-parse', 'HEAD']) : null;

/// Remembers that [commit] passed, for the pre-push hook.
void _record(String commit) {
  final common = Directory(_git(['rev-parse', '--git-common-dir'])!);
  File('${common.absolute.path}/ci-local/$commit').createSync(recursive: true);
}

/// On a signal: stops what is running, removes the container and fails.
List<StreamSubscription<ProcessSignal>> _watchSignals(
  Map<String, String> results,
) => [
  for (final (signal, number) in [
    (ProcessSignal.sighup, 1),
    (ProcessSignal.sigint, 2),
    (ProcessSignal.sigterm, 15),
  ])
    signal.watch().listen((_) async {
      if (_stoppedBy != null) return;
      _stoppedBy = signal;
      // Whoever read the output may be gone with the signal; go on anyway.
      try {
        await _starting;
        if (_upContainer != null) {
          await Process.run('docker', ['rm', '-f', _upContainer!]);
        }
        await _killTree(pid, andRoot: false);
        _report({
          for (final MapEntry(:key, :value) in results.entries)
            key: value == 'did not finish' ? 'STOPPED' : value,
        });
        stdout.writeln('ci_local: stopped by $signal; this run did not pass.');
        await stdout.flush();
      } finally {
        exit(128 + number);
      }
    }),
];

/// Never returns in a stopped run: the signal handler ends the process, and
/// nothing new may start or be called passed meanwhile.
Future<void> _unlessStopped() async {
  if (_stoppedBy != null) await Completer<void>().future;
}

/// When process [id] started, as [processes] lists it, or null if it is not
/// there. Linux counts from boot, which no clock change moves.
String? _startOf(int id, Map<int, String> processes) {
  if (!processes.containsKey(id)) return null;
  if (!Platform.isLinux) return processes[id];
  try {
    final stat = File('/proc/$id/stat').readAsStringSync();
    return stat.substring(stat.lastIndexOf(')') + 2).split(' ')[19];
  } on FileSystemException {
    return null;
  }
}

/// Every process and its start time, or null when `ps` did not say for sure.
Map<int, String>? _processes() {
  final ps = Process.runSync(
    'ps',
    ['-A', '-o', 'pid=', '-o', 'lstart='],
    environment: {'LC_ALL': 'C', 'TZ': 'UTC'},
  );
  if (ps.exitCode != 0) return null;
  final out = <int, String>{};
  for (final line in '${ps.stdout}'.trim().split('\n')) {
    final match = RegExp(r'^\s*(\d+)\s+(.*\S)').firstMatch(line);
    if (match != null) out[int.parse(match[1]!)] = match[2]!;
  }
  return out.containsKey(pid) ? out : null;
}

/// Removes the containers of runs that are dead for certain: labelled by this
/// host, and their process is gone or its id now belongs to a later one.
/// Anything without the labels stays.
Future<void> _removeLeftovers() async {
  final listed = await Process.run('docker', [
    'ps',
    '-a',
    '--filter',
    'label=$_pidLabel',
    '--format',
    '{{.Names}}\t{{.Label "$_pidLabel"}}\t{{.Label "$_startLabel"}}\t'
        '{{.Label "$_hostLabel"}}',
  ]);
  if (listed.exitCode != 0) return;
  for (final line in const LineSplitter().convert('${listed.stdout}')) {
    final fields = line.split('\t');
    if (fields.length != 4 || !fields[0].startsWith('ci-local-')) continue;
    final [name, id, start, host] = fields;
    final owner = int.tryParse(id);
    // Listed after the container: a run that started meanwhile is in it.
    final processes = _processes();
    if (owner == null ||
        start.isEmpty ||
        host != Platform.localHostname ||
        processes == null ||
        _startOf(owner, processes) == start) {
      continue;
    }
    stdout.writeln('ci_local: removing $name, left by a run that is gone.');
    await Process.run('docker', ['rm', '-f', name]);
  }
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
  int _steps = 0;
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
    final slot = _image == null ? null : await _takeSlot(_image);
    // Setting up Flutter clones the SDK into the shared volume when it is
    // not there yet; two runs doing that at once would trip over each other.
    final setup = steps.indexWhere((s) => s.$1.action == _setupFlutter);
    final setupEnd = steps.lastIndexWhere((s) => s.$1.action == _setupFlutter);
    RandomAccessFile? setupLock;
    try {
      if (_image != null) await _start();
      for (final (i, (step, env)) in steps.indexed) {
        if (_image != null && i == setup) {
          setupLock = await _lock(
            'setup',
            FileLock.exclusive,
            'another tool/ci_local.sh is setting up Flutter; waiting for it.',
          );
        }
        if (i > setupEnd) {
          setupLock?.closeSync();
          setupLock = null;
        }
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
      // In a stopped run the signal handler cleans up, and nothing else.
      await _unlessStopped();
      if (_container != null) await _stop();
      _state.deleteSync(recursive: true);
      setupLock?.closeSync();
      for (final file in slot ?? const <RandomAccessFile>[]) {
        file.closeSync();
      }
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
    // `flutter test` starts a test process per core it sees, and in a
    // container that is every core of the Docker VM, not the CPUs the
    // container may use: twenty of them came near the memory limit.
    if (_image != null) {
      run = run.replaceAllMapped(
        RegExp(r'\bflutter test\b'),
        (m) => '${m[0]} --concurrency=$_concurrency',
      );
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
        action: action,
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
    // Its own name for every step, so that no earlier one can answer for it.
    final end = 'end${_steps++}';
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
      'bash --noprofile --norc ${step.flags} $_stateDir/step.sh',
      // Written only when the step got to its end.
      r'code=$?',
      'echo "\$code" > $_stateDir/$end',
      r'exit "$code"',
    ].join('\n');
    File('${_state.path}/prelude.sh').writeAsStringSync(prelude);
    File('${_state.path}/step.sh').writeAsStringSync(step.run);

    final container = _container;
    final int code;
    if (container == null) {
      code = await _inherit('bash', [
        '--noprofile',
        '--norc',
        '${_state.path}/prelude.sh',
      ]);
    } else {
      for (final name in ['prelude.sh', 'step.sh']) {
        await _docker([
          'cp',
          '${_state.path}/$name',
          '$container:/tmp/ci/$name',
        ]);
      }
      code = await _inherit('docker', [
        'exec',
        container,
        'bash',
        '--noprofile',
        '--norc',
        '/tmp/ci/prelude.sh',
      ]);
    }
    await _unlessStopped();
    if (code != 0) return code;
    final said = container == null
        ? _read(File('${_state.path}/$end'))
        : '${(await Process.run('docker', ['exec', container, 'cat', '/tmp/ci/$end'])).stdout}';
    if (said.trim() == '0') return 0;
    stderr.writeln('ci_local: this step did not run to its end.');
    return 1;
  }

  /// Starts the job's container and copies the tree into it, as the runner's
  /// checkout would: tracked files and new ones, never ignored build output.
  Future<void> _start() async {
    final platform = '${job['runs-on']}'.contains('arm')
        ? 'linux/arm64'
        : 'linux/amd64';
    final name = 'ci-local-$pid-${DateTime.now().millisecondsSinceEpoch}';
    await _unlessStopped();
    _upContainer = name;
    final starting = _starting = Process.run('docker', [
      'run',
      '-d',
      '--rm',
      '--name',
      name,
      '--label',
      '$_pidLabel=$pid',
      '--label',
      '$_startLabel=${_startOf(pid, _processes() ?? const {}) ?? ''}',
      '--label',
      '$_hostLabel=${Platform.localHostname}',
      '--platform',
      platform,
      // Flutter names a temporary file after the pid of the `flutter` call
      // that writes it (bin/cache/engine.stamp.tmp.<pid>) in the clone every
      // container shares. Each container counting pids from 1 made two
      // runs at once move each other's file away; the VM's pids are unique.
      '--pid=host',
      '--cpus',
      _cpus,
      '--memory',
      _memory,
      for (final MapEntry(:key, :value) in _volumes.entries) ...[
        '-v',
        '$key:$value',
      ],
      _image!,
      'sleep',
      'infinity',
    ]);
    final started = await starting;
    await _unlessStopped();
    if (started.exitCode != 0) {
      await Process.run('docker', ['rm', '-f', name]);
      stderr.writeln(
        'ci_local: CI runs this job in $_image, so it runs in Docker here '
        'too, and Docker could not start it. Is Docker (or OrbStack) '
        'running?\n${started.stderr}',
      );
      exit(1);
    }
    _container = name;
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
      _upContainer = null;
    }
  }
}

class _Step {
  _Step({
    required this.title,
    required this.run,
    required this.dir,
    required this.flags,
    this.action,
  });

  final String title;
  final String run;
  final String? dir;
  final String flags;

  /// The local composite action the step comes from, if any.
  final String? action;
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

String _read(File file) => file.existsSync() ? file.readAsStringSync() : '';

String? _git(List<String> args) {
  final result = Process.runSync('git', args);
  return result.exitCode == 0 ? '${result.stdout}'.trim() : null;
}

/// Runs [executable] with this terminal and returns its exit code; 124, as
/// `timeout` does, when it was still running after [_stepLimit].
Future<int> _inherit(String executable, List<String> args) async {
  await _unlessStopped();
  final process = await Process.start(
    executable,
    args,
    mode: ProcessStartMode.inheritStdio,
  );
  return process.exitCode.timeout(
    _stepLimit,
    onTimeout: () async {
      stderr.writeln(
        '\nci_local: this step hung: still running after '
        '${_stepLimit.inMinutes} minutes, so it was stopped '
        '(SENNIT_CI_LOCAL_STEP_MINUTES changes the limit).',
      );
      await _killTree(process.pid);
      return 124;
    },
  );
}

/// Kills everything [root] started, and unless [andRoot] is false [root]
/// itself, each by its own id. What a container still runs goes with the
/// container.
Future<void> _killTree(int root, {bool andRoot = true}) async {
  final children = <int, List<int>>{};
  final ps = await Process.run('ps', ['-A', '-o', 'pid=', '-o', 'ppid=']);
  for (final line in '${ps.stdout}'.trim().split('\n')) {
    final ids = line.trim().split(RegExp(r'\s+')).map(int.parse).toList();
    (children[ids[1]] ??= []).add(ids[0]);
  }
  final tree = [root];
  for (var i = 0; i < tree.length; i++) {
    tree.addAll(children[tree[i]] ?? const []);
  }
  for (final id in andRoot ? tree : tree.skip(1)) {
    Process.killPid(id, ProcessSignal.sigkill);
  }
}

Future<void> _docker(List<String> args) async {
  final result = await Process.run('docker', args);
  if (result.exitCode != 0) {
    await _unlessStopped();
    throw StateError('docker ${args.join(' ')}: ${result.stderr}');
  }
}

/// A slot for one container job, out of [_slots] on this machine, across
/// every worktree. Closing the returned files releases it; so does the
/// process ending.
///
/// Runs of an older ci_local.dart take `sennit-ci-local.lock` exclusively
/// and start containers without `--pid=host`, so this one shares that lock
/// and never runs beside them.
Future<List<RandomAccessFile>> _takeSlot(String image) async {
  final legacy = await _lock(
    null,
    FileLock.shared,
    'an older tool/ci_local.sh is running a container job; waiting for it.',
  );
  var told = false;
  while (true) {
    for (var i = 0; i < _slots; i++) {
      if (i > 0 && !await _roomForAnother(image)) break;
      final file = _open('slot$i');
      try {
        await file.lock(FileLock.exclusive);
        if (told || i > 0) {
          stdout.writeln('ci_local: container slot ${i + 1} of $_slots.');
        }
        return [legacy, file];
      } on FileSystemException {
        file.closeSync();
      }
    }
    if (!told) {
      told = true;
      stdout.writeln(
        'ci_local: every container slot is taken ($_slots, or fewer while '
        'Docker is short of memory; SENNIT_CI_LOCAL_SLOTS sets it); waiting.',
      );
    }
    await Future<void>.delayed(const Duration(seconds: 3));
  }
}

/// Whether the Docker VM has memory free for one more container.
Future<bool> _roomForAnother(String image) async {
  final result = await Process.run('docker', [
    'run',
    '--rm',
    image,
    'cat',
    '/proc/meminfo',
  ]);
  final kb = RegExp(
    r'^MemAvailable:\s+(\d+) kB',
    multiLine: true,
  ).firstMatch('${result.stdout}')?[1];
  // Without an answer, assume there is room: a run that then fails to start
  // says why, and waiting for ever would not.
  if (result.exitCode != 0 || kb == null) return true;
  return int.parse(kb) * 1024 >= _bytes(_memory);
}

/// `5g`, `512m`, `4096k` or plain bytes, as `docker run --memory` takes them.
int _bytes(String size) {
  final match = RegExp(r'^(\d+)([bkmg]?)b?$').firstMatch(size.toLowerCase());
  if (match == null) {
    throw FormatException('SENNIT_CI_LOCAL_MEMORY: cannot read "$size"');
  }
  final shift = {'': 0, 'b': 0, 'k': 10, 'm': 20, 'g': 30}[match[2]]!;
  return int.parse(match[1]!) << shift;
}

RandomAccessFile _open(String? name) {
  final home = Platform.environment['HOME'];
  final path = name == null
      ? '$home/.cache/sennit-ci-local.lock'
      : '$home/.cache/sennit-ci-local.$name.lock';
  return (File(
    path,
  )..createSync(recursive: true)).openSync(mode: FileMode.append);
}

/// The lock file [name] in [mode], waiting with [waiting] if it is held.
Future<RandomAccessFile> _lock(
  String? name,
  FileLock mode,
  String waiting,
) async {
  final file = _open(name);
  try {
    await file.lock(mode);
  } on FileSystemException {
    stdout.writeln('ci_local: $waiting');
    await file.lock(
      mode == FileLock.shared
          ? FileLock.blockingShared
          : FileLock.blockingExclusive,
    );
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
    await _unlessStopped();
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
