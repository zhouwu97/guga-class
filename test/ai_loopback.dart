import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/session.dart';

import 'fixtures/responses.dart';

class LoopbackHttp extends HttpOverrides {}

/// 保留接收端原始字节，响应可等到宿主撤权或切换会话之后再放行。
class ModelLoopback {
  ModelLoopback._(this.server);

  final HttpServer server;
  bool responses = false;
  String encode(Data reply) =>
      jsonEncode(responses ? responseFixture(reply) : reply);
  final paths = <String>[];
  final bytes = <List<int>>[];
  final replies = <FutureOr<void> Function(HttpResponse)>[];
  List<Data> get bodies => [
    for (final b in bytes)
      if (responses)
        logicalRequest(jsonDecode(utf8.decode(b)))
      else
        jsonDecode(utf8.decode(b)) as Data,
  ];
  AiEndpoint get endpoint => (
    url: 'http://127.0.0.1:${server.port}/v1',
    key: 'local-test-key',
    model: 'test',
    effort: null,
  );

  static Future<ModelLoopback> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final model = ModelLoopback._(server);
    server.listen((request) async {
      if (model.responses) expect(request.uri.path, '/v1/responses');
      model.paths.add(request.uri.path);
      model.bytes.add(
        await request.fold<List<int>>([], (a, b) => a..addAll(b)),
      );
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (model.replies.isEmpty) {
        response.statusCode = 500;
      } else {
        await model.replies.removeAt(0)(response);
      }
      await response.close();
    });
    return model;
  }

  static Data answer(String text, {Data? usage}) => {
    'choices': [
      {
        'message': {'content': text},
      },
    ],
    if (usage != null) 'usage': usage,
  };

  void reply(String text, {Data? usage}) {
    replies.add((res) => res.write(encode(answer(text, usage: usage))));
  }

  void tool(String name, Object args, {Data? usage}) {
    replies.add(
      (res) => res.write(
        encode({
          'choices': [
            {
              'message': {
                'tool_calls': [
                  {
                    'id': 'call-1',
                    'type': 'function',
                    'function': {
                      'name': name,
                      'arguments': args is String ? args : jsonEncode(args),
                    },
                  },
                ],
              },
            },
          ],
          if (usage != null) 'usage': usage,
        }),
      ),
    );
  }

  /// 同一次回复里连续调用 [count] 次同名工具。
  void batch(String name, int count, Data Function(int) args) {
    replies.add(
      (res) => res.write(
        encode({
          'choices': [
            {
              'message': {
                'tool_calls': [
                  for (var i = 0; i < count; i++)
                    {
                      'id': '$name-$i',
                      'type': 'function',
                      'function': {
                        'name': name,
                        'arguments': jsonEncode(args(i)),
                      },
                    },
                ],
              },
            },
          ],
        }),
      ),
    );
  }
}
