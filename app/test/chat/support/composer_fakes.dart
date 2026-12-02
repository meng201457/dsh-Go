// Fakes for the composer's `@` references: an RPC carrier that answers like
// DSH 0.2.1-rc.2 did against a throwaway `dsh web`
// (`fileReferences/list`, `sessionReferenceResolver/candidates`,
// `session/list`).
//
// 瘦身包不带声音：朗读/语音通话/本机语音模型已删除，脚本化语音桥与
// 静音 WAV / speech:catalog 夹具一并移除。

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

typedef RpcHandler = Object? Function(Map<String, Object?> args);

/// Answers unary calls from [handlers]; anything else is a 404, as the HTTP
/// carrier reports an endpoint the Host does not serve.
class FakeRpcCarrier extends DshCarrier {
  FakeRpcCarrier(this.handlers);

  final Map<String, RpcHandler> handlers;
  final calls = <(String, Map<String, Object?>)>[];

  List<Map<String, Object?>> argsOf(String endpoint) => [
    for (final (e, a) in calls)
      if (e == endpoint) a,
  ];

  @override
  String get kind => 'fake';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    calls.add((endpoint, args));
    final handler = handlers[endpoint];
    if (handler == null) {
      throw DshHttpException(404, 'endpoint $endpoint is not served by this Host');
    }
    return RpcOk(handler(args));
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) => Future.error(const DshTransportException('no mux in tests'));

  @override
  Future<void> close() async {}
}

/// The workspace of the reference fixtures.
const fakeCwd = '/root/shop';

/// A host with a small workspace and a few conversations; `main` is the
/// open one, `child` its subagent.
FakeRpcCarrier referenceHost({DateTime? now}) {
  final t = now ?? DateTime(2026, 10, 24, 12);
  int ago(Duration d) => t.subtract(d).millisecondsSinceEpoch;
  const files = [
    {'path': 'README.md', 'kind': 'file'},
    {'path': 'lib', 'kind': 'directory'},
    {'path': 'lib/main.dart', 'kind': 'file'},
    {'path': 'lib/ui', 'kind': 'directory'},
    {'path': 'lib/ui/login page.dart', 'kind': 'file'},
    {'path': 'docs/guide.md', 'kind': 'file'},
  ];
  final sessions = <Map<String, Object?>>[
    {
      'sessionId': 'login',
      'label': '修复登录重复提交',
      'sameWorkspace': true,
      'cwd': fakeCwd,
      'createdAt': ago(const Duration(days: 2)),
      'mention': formatSessionMention('login', '修复登录重复提交'),
    },
    {
      'sessionId': 'child',
      'label': 'child',
      'displayTitle': '检查依赖',
      'sameWorkspace': true,
      'cwd': fakeCwd,
      'createdAt': ago(const Duration(minutes: 20)),
      'mention': formatSessionMention('child', '检查依赖'),
    },
    {
      'sessionId': 'notes',
      'label': '周报草稿',
      'sameWorkspace': false,
      'cwd': '/root/notes',
      'createdAt': ago(const Duration(days: 40)),
      'mention': formatSessionMention('notes', '周报草稿'),
    },
  ];
  Map<String, Object?> summary(String id, Duration age, {String? parent, String? origin, String cwd = fakeCwd}) => {
    'sessionId': id,
    'updatedAt': ago(age),
    'running': false,
    'blank': false,
    'agentAvailable': true,
    'cwd': cwd,
    'parentSessionId': ?parent,
    'origin': ?origin,
  };
  return FakeRpcCarrier({
    'fileReferences/list': (args) {
      final q = (args['query'] as String?) ?? '';
      final slash = q.lastIndexOf('/');
      if (q.isEmpty || slash >= 0) {
        final dir = slash < 0 ? '' : q.substring(0, slash);
        final rest = slash < 0 ? '' : q.substring(slash + 1);
        return [
          for (final f in files)
            if (_parent(f['path']!) == dir && f['path']!.split('/').last.startsWith(rest)) f,
        ];
      }
      return [
        for (final f in files)
          if (f['path']!.toLowerCase().contains(q.toLowerCase())) f,
      ];
    },
    'sessionReferenceResolver/candidates': (args) {
      final q = ((args['query'] as String?) ?? '').toLowerCase();
      return [
        for (final s in sessions)
          if (q.isEmpty ||
              (s['label'] as String).toLowerCase().contains(q) ||
              ((s['displayTitle'] as String?) ?? '').toLowerCase().contains(q) ||
              (s['sessionId'] as String).contains(q))
            s,
      ];
    },
    'session/list': (_) => {
      'items': [
        summary('main', const Duration(minutes: 1)),
        summary('login', const Duration(hours: 3)),
        summary('child', const Duration(minutes: 5), parent: 'main', origin: 'subagent'),
        summary('notes', const Duration(days: 40), cwd: '/root/notes'),
      ],
    },
  });
}

String _parent(String path) {
  final slash = path.lastIndexOf('/');
  return slash < 0 ? '' : path.substring(0, slash);
}


