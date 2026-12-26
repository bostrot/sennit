import 'package:test/test.dart';
import 'package:weft_mcp/weft_mcp.dart';

class _Settings implements WeftMcpSettings {
  final List<(String, Map<String, Object?>)> calls = [];
  McpSettingsResult answer = const McpSettingsResult(
    McpSettingsStatus.changed,
    'Changed from light to dark for Anna.',
    setting: 'theme',
  );

  McpSettingsResult _note(String what, Map<String, Object?> args) {
    calls.add((what, args));
    return answer;
  }

  @override
  Future<McpSettingsResult> find(McpApiKey c, Map<String, Object?> a) async =>
      _note('find', a);
  @override
  Future<McpSettingsResult> change(McpApiKey c, Map<String, Object?> a) async =>
      _note('change', a);
  @override
  Future<McpSettingsResult> undo(McpApiKey c, Map<String, Object?> a) async =>
      _note('undo', a);
}

class _NoData implements WeftMcpDataSource {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('reached the app: ${invocation.memberName}');
}

const _tools = {'find_settings', 'change_setting', 'undo_setting'};

void main() {
  late _Settings settings;
  late WeftToolRegistry registry;

  McpApiKey key(Set<McpScope> scopes) =>
      McpApiKey.inProcess(id: 'k', scopes: scopes);
  Set<String> names(WeftToolRegistry registry, Set<McpScope> scopes) => {
    for (final tool in registry.toolsFor(key(scopes))) tool.name,
  };

  setUp(() {
    settings = _Settings();
    registry = WeftToolRegistry(dataSource: _NoData()).withSettings(settings);
  });

  test('without something behind them there are no such tools', () {
    final bare = WeftToolRegistry(dataSource: _NoData());
    expect(names(bare, McpScope.values.toSet()).intersection(_tools), isEmpty);
  });

  test('only their own scope gives them, and it gives nothing else', () {
    expect(names(registry, {McpScope.settings}), _tools);
    expect(
      names(registry, {
        McpScope.read,
        McpScope.send,
        McpScope.admin,
      }).intersection(_tools),
      isEmpty,
    );
  });

  test('a call without the scope does not get there', () async {
    for (final tool in _tools) {
      final outcome = await registry.call(tool, const {
        'setting': 'theme',
        'value': 'dark',
      }, key: key({McpScope.read, McpScope.send, McpScope.admin}));
      expect(outcome.ok, isFalse, reason: tool);
    }
    expect(settings.calls, isEmpty);
    expect(registry.auditLog.denials, hasLength(3));
  });

  test('a key from before the scope existed does not have it', () {
    final old = McpApiKey.fromJson(const {
      'id': 'old',
      'label': 'Desk',
      'salt': 'x',
      'hash': 'x',
      'scopes': ['read', 'send', 'admin'],
      'created_at': '2026-01-01T00:00:00.000Z',
    });
    expect(old.allows(McpScope.settings), isFalse);
  });

  test('a view and the outgoing tools keep them', () {
    expect(names(registry.view(_NoData()), {McpScope.settings}), _tools);
  });

  test('the log has the setting and the status, not what was said', () async {
    await registry.call('change_setting', const {
      'setting': 'theme',
      'value': 'dark',
      'chat': 'Anna',
    }, key: key({McpScope.settings}));
    final entry = registry.auditLog.entries.last;
    expect(entry.detail, contains('theme: changed'));
    expect('$entry', isNot(contains('Anna')));
  });

  test('what was not done is not an answer that reads like done', () {
    const refused = McpSettingsResult.refused('Nothing was changed.');
    expect(refused.toJson()['status'], 'not_done');
    for (final status in McpSettingsStatus.values) {
      final result = McpSettingsResult(status, 'x').toJson();
      expect(result['status'], isNotEmpty);
      expect(result['message'], 'x');
    }
  });
}
