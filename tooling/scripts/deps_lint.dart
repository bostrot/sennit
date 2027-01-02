/// Fails when a dependency breaks the layering of the workspace.
///
/// Run from the workspace root:
///
/// ```
/// dart run tooling/scripts/deps_lint.dart           # check
/// dart run tooling/scripts/deps_lint.dart --prune   # drop stale baseline entries
/// dart run tooling/scripts/deps_lint.dart --init    # write a missing baseline
/// ```
///
/// Three rules, from `docs/architecture/modularization.md` ("Dependency rules
/// in CI"):
///
/// 1. **Packages.** Every workspace member is classified in [_layers] below,
///    and a `pubspec.yaml` dependency on another member must follow
///    [_mayDependOn]. A member missing from the table fails, so adding a
///    package means deciding its layer, in review.
/// 2. **Inside the app.** Every import and export in `apps/weft/lib` is read,
///    and an edge `features/<a> → features/<b>`, `services → features`,
///    `services → app` or `app → features` fails unless it is listed in
///    `tooling/deps_baseline.json`. A listed edge that no longer exists fails
///    too, so the baseline can only shrink: a change that removes a tangle
///    removes its line (`--prune` does that), and adding a line is a visible
///    decision in the diff.
/// 3. **Feature packages** (none yet) import no adapter (`weft_matrix`,
///    `weft_store`) and no other feature package.
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:yaml/yaml.dart';

const _baselinePath = 'tooling/deps_baseline.json';
const _appDir = 'apps/weft';
const _appPackage = 'weft';

enum _Layer { foundation, algorithm, adapter, feature, testkit, app, tooling }

/// Every workspace member and the root, by package name.
const _layers = <String, _Layer>{
  'weft_workspace': _Layer.tooling,
  'weft': _Layer.app,
  // Foundation: types every layer shares.
  'weft_core': _Layer.foundation,
  'weft_domain': _Layer.foundation,
  'weft_design': _Layer.foundation,
  // Algorithm packages: pure logic and formats, no I/O of their own.
  'weft_attachments': _Layer.algorithm,
  'weft_autoreply': _Layer.algorithm,
  'weft_backup': _Layer.algorithm,
  'weft_bridges': _Layer.algorithm,
  'weft_call': _Layer.algorithm,
  'weft_crispasr': _Layer.algorithm,
  'weft_mcp': _Layer.algorithm,
  'weft_merge': _Layer.algorithm,
  'weft_notify': _Layer.algorithm,
  'weft_remote': _Layer.algorithm,
  'weft_richtext': _Layer.algorithm,
  'weft_search': _Layer.algorithm,
  'weft_share': _Layer.algorithm,
  'weft_sms': _Layer.algorithm,
  'weft_snapshot': _Layer.algorithm,
  'weft_sync': _Layer.algorithm,
  'weft_transcribe': _Layer.algorithm,
  // Adapters: the Matrix session, storage, the AI core and platform code.
  'weft_matrix': _Layer.adapter,
  'weft_store': _Layer.adapter,
  'weft_ai': _Layer.adapter,
  'weft_keep_alive': _Layer.adapter,
};

/// Which layers a layer may depend on. Algorithm packages build on each other
/// (`weft_notify` on `weft_richtext`, `weft_sms` on `weft_merge`); pub keeps
/// that acyclic.
const _mayDependOn = <_Layer, Set<_Layer>>{
  _Layer.foundation: {_Layer.foundation},
  _Layer.algorithm: {_Layer.foundation, _Layer.algorithm},
  _Layer.adapter: {_Layer.foundation, _Layer.algorithm},
  _Layer.feature: {_Layer.foundation, _Layer.algorithm},
  _Layer.testkit: {_Layer.foundation, _Layer.algorithm},
  _Layer.app: {..._Layer.values},
  _Layer.tooling: {..._Layer.values},
};

/// What a feature package may additionally use in `dev_dependencies`.
const _devOnly = <_Layer, Set<_Layer>>{
  _Layer.feature: {_Layer.testkit},
};

/// Imports a feature package must not make, besides other feature packages.
/// `weft_ai` is not one: a feature asks a model through its `LlmClient` port.
const _adapters = {'weft_matrix', 'weft_store'};

void main(List<String> args) {
  final prune = args.contains('--prune');
  final init = args.contains('--init');
  final unknown = args.where((a) => a != '--prune' && a != '--init');
  if (unknown.isNotEmpty) {
    stderr.writeln('deps_lint: unknown argument ${unknown.first}');
    exit(2);
  }

  final failures = <String>[
    ..._checkPackages(),
    ..._checkFeaturePackages(),
    ..._checkApp(prune: prune, init: init),
  ];
  if (failures.isNotEmpty) {
    failures.forEach(stdout.writeln);
    stderr.writeln(
      '${failures.length} dependency problem(s); see '
      'docs/architecture/modularization.md, "Dependency rules in CI".',
    );
    exit(1);
  }
  stdout.writeln(
    'Dependencies follow the layers; baseline: '
    '${_summary.isEmpty ? 'empty' : _summary.join(', ')}.',
  );
}

// ---------------------------------------------------------------------------
// Rule 1: packages.

class _Member {
  _Member(this.dir, this.name, this.deps, this.devDeps);
  final String dir;
  final String name;
  final Set<String> deps;
  final Set<String> devDeps;
}

List<_Member> _members() {
  final root = loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
  final dirs = <String>['.', ...(root['workspace'] as YamlList).cast<String>()];
  return [
    for (final dir in dirs)
      () {
        final spec =
            loadYaml(File('$dir/pubspec.yaml').readAsStringSync()) as YamlMap;
        Set<String> keys(Object? map) =>
            map is YamlMap ? {...map.keys.cast<String>()} : <String>{};
        return _Member(
          dir,
          spec['name'] as String,
          keys(spec['dependencies']),
          keys(spec['dev_dependencies']),
        );
      }(),
  ];
}

List<String> _checkPackages() {
  final members = _members();
  final names = {for (final m in members) m.name};
  final failures = <String>[];
  for (final m in members) {
    final layer = _layers[m.name];
    if (layer == null) {
      failures.add(
        '${m.dir}/pubspec.yaml: ${m.name} has no layer; add it to _layers '
        'in tooling/scripts/deps_lint.dart',
      );
      continue;
    }
    void check(Set<String> deps, Set<_Layer> allowed, String section) {
      for (final dep in deps.where(names.contains)) {
        final to = _layers[dep];
        if (to == null || allowed.contains(to)) continue;
        failures.add(
          '${m.dir}/pubspec.yaml: ${m.name} (${layer.name}) must not depend '
          'on $dep (${to.name}) in $section',
        );
      }
    }

    final allowed = _mayDependOn[layer]!;
    check(m.deps, allowed, 'dependencies');
    check(m.devDeps, {...allowed, ...?_devOnly[layer]}, 'dev_dependencies');
  }
  for (final name in _layers.keys.where((n) => !names.contains(n))) {
    failures.add(
      'tooling/scripts/deps_lint.dart: $name is in _layers but not in the '
      'workspace; remove it',
    );
  }
  return failures;
}

// ---------------------------------------------------------------------------
// Rule 3: feature packages.

List<String> _checkFeaturePackages() {
  final failures = <String>[];
  for (final m in _members()) {
    if (_layers[m.name] != _Layer.feature) continue;
    for (final file in _dartFiles(m.dir)) {
      for (final uri in _directiveUris(file)) {
        final match = RegExp(r'^package:([a-z0-9_]+)/').firstMatch(uri);
        final package = match?.group(1);
        if (package == null || package == m.name) continue;
        if (_adapters.contains(package) || _layers[package] == _Layer.feature) {
          failures.add('$file: a feature package must not import $uri');
        }
      }
    }
  }
  return failures;
}

// ---------------------------------------------------------------------------
// Rule 2: folders inside the app.

/// `features/<x>`, `services/<x>`, `app`, or null for the rest
/// (`data`, `l10n`, `main.dart`), which the rules do not constrain.
String? _area(String libPath) {
  final parts = libPath.split('/');
  if (parts.length > 2 && (parts[0] == 'features' || parts[0] == 'services')) {
    return '${parts[0]}/${parts[1]}';
  }
  if (parts.length > 1 && parts[0] == 'app') return 'app';
  return null;
}

/// The rule an edge between two areas breaks, or null.
String? _rule(String from, String to) {
  if (from.startsWith('features/') && to.startsWith('features/')) {
    return from == to ? null : 'features → features';
  }
  if (from.startsWith('services/') && to.startsWith('features/')) {
    return 'services → features';
  }
  if (from.startsWith('services/') && to == 'app') return 'services → app';
  if (from == 'app' && to.startsWith('features/')) return 'app → features';
  return null;
}

/// Every edge in `apps/weft/lib` that breaks a rule, as
/// `from.dart → to.dart` (paths under `lib/`), grouped by rule.
Map<String, Set<String>> _appEdges() {
  final lib = '$_appDir/lib';
  final edges = <String, Set<String>>{};
  for (final file in _dartFiles(lib)) {
    final from = file.substring(lib.length + 1);
    final fromArea = _area(from);
    if (fromArea == null) continue;
    for (final uri in _directiveUris(file)) {
      final String to;
      if (uri.startsWith('package:$_appPackage/')) {
        to = uri.substring('package:$_appPackage/'.length);
      } else if (uri.contains(':')) {
        continue;
      } else {
        final resolved = Uri.parse(from).resolve(uri).path;
        if (resolved.startsWith('../')) continue;
        to = resolved;
      }
      final toArea = _area(to);
      if (toArea == null) continue;
      final rule = _rule(fromArea, toArea);
      if (rule == null) continue;
      edges.putIfAbsent(rule, () => {}).add('$from → $to');
    }
  }
  return edges;
}

List<String> _checkApp({required bool prune, required bool init}) {
  final current = _appEdges();
  _summary = [
    for (final MapEntry(key: rule, value: edges) in current.entries)
      '$rule ${edges.length}',
  ];
  final file = File(_baselinePath);
  if (!file.existsSync()) {
    // Only an explicit --init records what exists: a deleted baseline must
    // not pass by quietly accepting every edge again.
    if (!init) {
      return ['$_baselinePath: missing; restore it (--init writes a new one)'];
    }
    _writeBaseline(file, current);
    stdout.writeln('$_baselinePath: written.');
    return const [];
  }

  final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final baseline = <String, Set<String>>{
    for (final MapEntry(:key, :value)
        in (json['edges'] as Map<String, dynamic>).entries)
      key: {...(value as List).cast<String>()},
  };
  final failures = <String>[];
  for (final MapEntry(key: rule, value: edges) in current.entries) {
    for (final edge in edges.difference(baseline[rule] ?? const {})) {
      failures.add(
        '$_appDir/lib/${edge.split(' → ').first}: new $rule import: $edge',
      );
    }
  }
  final stale = <String, Set<String>>{
    for (final MapEntry(key: rule, value: edges) in baseline.entries)
      rule: edges.difference(current[rule] ?? const {}),
  }..removeWhere((_, edges) => edges.isEmpty);

  if (prune) {
    // Only ever removes: a new edge still fails above.
    _writeBaseline(file, {
      for (final MapEntry(key: rule, value: edges) in baseline.entries)
        rule: edges.intersection(current[rule] ?? const {}),
    });
    final removed = stale.values.fold(0, (n, e) => n + e.length);
    stdout.writeln('$_baselinePath: removed $removed stale edge(s).');
  } else {
    for (final MapEntry(key: rule, value: edges) in stale.entries) {
      for (final edge in edges) {
        failures.add(
          '$_baselinePath: $rule edge no longer exists, remove it '
          '(or run with --prune): $edge',
        );
      }
    }
    final counts = json['counts'] as Map<String, dynamic>;
    for (final MapEntry(key: rule, value: edges) in baseline.entries) {
      if (counts[rule] != edges.length) {
        failures.add(
          '$_baselinePath: "counts" says ${counts[rule]} $rule edge(s), '
          '"edges" lists ${edges.length}; run with --prune',
        );
      }
    }
  }

  return failures;
}

/// The app's edges per rule, for the line printed when everything passes.
List<String> _summary = const [];

void _writeBaseline(File file, Map<String, Set<String>> edges) {
  const rules = [
    'features → features',
    'services → features',
    'services → app',
    'app → features',
  ];
  final sorted = <String, Object>{
    'about':
        'Imports in apps/weft/lib that break the folder rules and existed '
        'when tooling/scripts/deps_lint.dart was added. It may only shrink: '
        'remove an edge in the change that removes the import. See '
        'docs/architecture/modularization.md.',
    'counts': {for (final rule in rules) rule: edges[rule]?.length ?? 0},
    'edges': {
      for (final rule in rules) rule: [...?edges[rule]]..sort(),
    },
  };
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(sorted)}\n',
  );
}

// ---------------------------------------------------------------------------
// Files.

Iterable<String> _dartFiles(String dir) sync* {
  final root = Directory(dir);
  if (!root.existsSync()) return;
  final files =
      root
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => f.path)
          .where(
            (p) =>
                p.endsWith('.dart') &&
                !p.contains('/.dart_tool/') &&
                !p.contains('/build/'),
          )
          .toList()
        ..sort();
  yield* files;
}

/// The URIs of every import and export in [path], conditional ones included.
List<String> _directiveUris(String path) {
  final unit = parseString(
    content: File(path).readAsStringSync(),
    path: File(path).absolute.path,
    throwIfDiagnostics: false,
  ).unit;
  return [
    for (final directive in unit.directives)
      if (directive is NamespaceDirective) ...[
        ?directive.uri.stringValue,
        for (final config in directive.configurations) ?config.uri.stringValue,
      ],
  ];
}
