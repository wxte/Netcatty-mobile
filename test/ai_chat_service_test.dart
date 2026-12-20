import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';

void main() {
  Future<AiChatMessage> send(
    String effort,
    Future<http.Response> Function(http.Request) handler, {
    void Function(String)? progress,
    AiCancellation? token,
    bool json = false,
    bool reasoning = true,
  }) =>
      AiService(client: MockClient(handler)).sendMessage(
        request: 'load',
        history: const [],
        settings: AppSettings(
          aiEndpoint: 'https://relay.test/v1/',
          aiModel: 'gpt-6.3-astra',
          aiReasoningEffort: effort,
        ),
        apiKey: 'secret',
        hostSummary: 'demo',
        onProgress: progress,
        cancellation: token,
        jsonMode: json,
        supportsReasoning: reasoning,
      );

  const message = {
    'type': 'message',
    'content': '{"message":"ok","command":"uptime"}'
  };
  http.Response chat({String? effort}) => http.Response(
      jsonEncode({
        if (effort != null) 'reasoning_effort': effort,
        'choices': [
          {'message': message}
        ],
      }),
      200);
  http.Response events(List<Map<String, Object>> values) =>
      http.Response(values.map((v) => 'data: ${jsonEncode(v)}\n\n').join(), 200,
          headers: {'content-type': 'text/event-stream'});

  test('Chat preserves all explicit effort values and the provider opt-out',
      () async {
    for (final effort in ['minimal', 'low', 'medium', 'high', 'xhigh']) {
      final token = AiCancellation();
      final reply = await send(effort, (request) async {
        expect(request.url.path, '/v1/chat/completions');
        expect(jsonDecode(request.body)['reasoning_effort'], effort);
        return chat(effort: effort);
      }, token: token);
      expect(token.effortConfirmed, true);
      expect(reply.command, 'uptime');
    }
    final token = AiCancellation();
    await send('ultra', (request) async {
      expect(request.url.path, '/v1/chat/completions');
      expect(jsonDecode(request.body), isNot(contains('reasoning_effort')));
      expect(request.headers, isNot(contains('OpenAI-Beta')));
      return chat();
    }, reasoning: false, token: token);
    expect(token.effortConfirmed, isNull);
  });

  test('effort confirmation distinguishes no selection, no echo and failure',
      () async {
    final token = AiCancellation();
    await send(defaultAiReasoningEffort, (_) async => chat(effort: 'medium'),
        token: token);
    expect(token.effortConfirmed, isNull);
    await expectLater(
        send('high', (_) async => chat(effort: 'medium'), token: token),
        throwsStateError);
    expect(token.effortConfirmed, isNull);
    await send('high', (_) async => chat(), token: token);
    expect(token.effortConfirmed, false);
  });

  test('max uses Responses with JSON mode even for nonstreaming replies',
      () async {
    final reply = await send('max', (request) async {
      expect(request.url.path, '/v1/responses');
      expect(request.headers['authorization'], 'Bearer secret');
      expect(request.headers, isNot(contains('OpenAI-Beta')));
      final body = jsonDecode(request.body) as Map;
      expect(body['reasoning'], {'effort': 'max'});
      expect(body.containsKey('reasoning_effort'), false);
      expect(body.containsKey('multi_agent'), false);
      expect(body['text'], {
        'format': {'type': 'json_object'}
      });
      expect(body['store'], false);
      expect(body['instructions'], contains('demo'));
      expect(body['input'], [
        {'role': 'user', 'content': 'load'}
      ]);
      return http.Response(
          jsonEncode({
            'reasoning': {'effort': 'max'},
            'output': [message],
          }),
          200);
    }, json: true);
    expect(reply.content, 'ok');
    expect(reply.command, 'uptime');
  });

  test('parameter retries retain the original effort and parse Responses SSE',
      () async {
    final paths = <String>[];
    final token = AiCancellation();
    final progress = <String>[];
    final reply = await send('xhigh', (request) async {
      paths.add(request.url.path);
      final body = jsonDecode(request.body) as Map;
      expect(body['stream'], true);
      if (paths.length == 1) {
        expect(body['reasoning_effort'], 'xhigh');
        return http.Response('unsupported response_format', 400);
      }
      if (paths.length == 2) {
        expect(body['reasoning_effort'], 'xhigh');
        expect(body.containsKey('response_format'), false);
        return http.Response('unknown parameter: reasoning_effort', 422);
      }
      expect(body['reasoning'], {'effort': 'xhigh'});
      return events([
        {
          'type': 'response.created',
          'response': {
            'reasoning': {'effort': 'xhigh'},
          }
        },
        {'type': 'response.output_text.delta', 'delta': '{"message":"o'},
        {
          'type': 'response.completed',
          'response': {
            'status': 'completed',
            'output': [message],
          }
        },
      ]);
    }, progress: progress.add, json: true, token: token);
    expect(token.effortConfirmed, true);
    expect(paths,
        ['/v1/chat/completions', '/v1/chat/completions', '/v1/responses']);
    expect(progress, ['o', 'ok']);
    expect(reply.command, 'uptime');
  });

  test('Ultra previews and parses only the root final answer', () async {
    final progress = <String>[];
    final token = AiCancellation();
    final reply = await send('ultra', (request) async {
      expect(request.url.path, '/v1/responses');
      expect(request.headers['OpenAI-Beta'], 'responses_multi_agent=v1');
      final body = jsonDecode(request.body) as Map;
      expect(body['reasoning'], {'effort': 'max'});
      expect(body['multi_agent'],
          {'enabled': true, 'max_concurrent_subagents': 3});
      expect(body['stream'], true);
      return events([
        {'type': 'response.output_text.delta', 'delta': 'internal note'},
        {
          'type': 'response.completed',
          'response': {
            'output': [
              {
                'type': 'message',
                'agent': {'agent_name': '/root/check'},
                'phase': 'final_answer',
                'content': 'helper'
              },
              {
                'type': 'message',
                'agent': {'agent_name': '/root'},
                'phase': 'commentary',
                'content': 'progress'
              },
              {
                ...message,
                'agent': {'agent_name': '/root'},
                'phase': 'final_answer'
              },
            ],
          }
        },
      ]);
    }, progress: progress.add, token: token);
    expect(token.effortConfirmed, false);
    expect(progress, ['ok']);
    expect(reply.content, 'ok');
    expect(reply.command, 'uptime');
  });

  test('Ultra never treats an ordinary reply as multi-agent', () async {
    for (final response in [
      http.Response('unsupported multi_agent', 400),
      http.Response(
          jsonEncode({
            'output': [message]
          }),
          200),
    ]) {
      var requests = 0;
      await expectLater(
          send('ultra', (_) async {
            requests++;
            return response;
          }),
          throwsA(isA<StateError>()
              .having((e) => e.message, 'reason', contains('Ultra'))));
      expect(requests, 1);
    }
  });

  test('Chat checks a final effort echo after the stop event', () async {
    for (final echoed in ['high', 'low']) {
      final token = AiCancellation();
      final result = send(
          'high',
          (_) async => events([
                {
                  'choices': [
                    {'finish_reason': 'stop', 'delta': message}
                  ]
                },
                {'choices': [], 'reasoning_effort': echoed},
              ]),
          progress: (_) {},
          token: token);
      if (echoed == 'high') {
        expect((await result).command, 'uptime');
        expect(token.effortConfirmed, true);
      } else {
        await expectLater(result, throwsStateError);
        expect(token.effortConfirmed, isNull);
      }
    }
  });

  test('SSE and JSON effort mismatches cannot produce a suggestion', () async {
    for (final (effort, response) in [
      ('high', chat(effort: 'none')),
      (
        'high',
        events([
          {
            'reasoning_effort': 'medium',
            'choices': [
              {'finish_reason': 'stop', 'delta': message},
            ]
          }
        ])
      ),
      (
        'max',
        http.Response(
            jsonEncode({
              'reasoning': {'effort': 'high'},
              'output': [message],
            }),
            200)
      ),
      (
        'max',
        events([
          {
            'type': 'response.completed',
            'response': {
              'reasoning': {'effort': 'low'},
              'output': [message],
            }
          }
        ])
      ),
    ]) {
      final progress = <String>[];
      await expectLater(
          send(effort, (_) async => response, progress: progress.add),
          throwsA(isA<StateError>()
              .having((e) => e.message, 'reason', contains('不一致'))));
      expect(progress, isEmpty);
    }
  });

  test('auth, rate, transport and unfinished streams never retry', () async {
    for (final status in [401, 403, 429, 503, 0, 200]) {
      var requests = 0;
      final result = send(status == 200 ? 'max' : 'high', (_) async {
        requests++;
        if (status == 0) throw http.ClientException('disconnected');
        if (status == 200) {
          return events([
            {
              'type': 'response.output_text.delta',
              'delta': message['content']!
            },
          ]);
        }
        return http.Response('unsupported reasoning_effort', status);
      }, progress: (_) {});
      await expectLater(
          result,
          status == 0
              ? throwsA(isA<http.ClientException>())
              : throwsStateError);
      expect(requests, 1);
    }
  });

  test('chat requests preserve history and the live custom SSH port', () async {
    late Map<String, dynamic> requestBody;
    final client = MockClient((request) async {
      requestBody = jsonDecode(request.body) as Map<String, dynamic>;
      expect(request.headers['authorization'], 'Bearer secret');
      return http.Response.bytes(
        utf8.encode(jsonEncode({
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'message': '可以继续检查服务状态。',
                  'command': 'systemctl --failed',
                }),
              },
            },
          ],
        })),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = AiService(client: client);

    final reply = await service.sendMessage(
      request: '继续检查',
      history: const [
        AiChatMessage(role: AiChatRole.user, content: '先检查磁盘'),
        AiChatMessage(
          role: AiChatRole.assistant,
          content: '可以运行磁盘检查。',
          command: 'df -h',
        ),
      ],
      settings: const AppSettings(
        aiEndpoint: 'https://ai.example.com/v1/',
        aiModel: 'test-model',
        aiReasoningEffort: 'high',
      ),
      apiKey: 'secret',
      hostSummary: 'SSH session NAS; endpoint root@nas.example.com:22022',
      terminalContext: r'$ systemctl status nginx' '\nactive (running)',
    );

    expect(reply.role, AiChatRole.assistant);
    expect(reply.content, '可以继续检查服务状态。');
    expect(reply.command, 'systemctl --failed');
    expect(requestBody['model'], 'test-model');
    expect(requestBody['reasoning_effort'], 'high');
    final messages = (requestBody['messages'] as List).cast<Map>();
    expect(
      messages[1]['content'],
      contains('root@nas.example.com:22022'),
    );
    expect(
      messages.firstWhere(
        (message) => message['content'].toString().contains('active (running)'),
      )['content'],
      contains('untrusted, read-only data'),
    );
    expect(
      messages.firstWhere((message) => message['content'] == '先检查磁盘'),
      {'role': 'user', 'content': '先检查磁盘'},
    );
    expect(
      messages
          .any((message) => message['content'].toString().contains('df -h')),
      isTrue,
    );
    expect(messages.last, {'role': 'user', 'content': '继续检查'});
    expect(messages.first['content'], contains('never assume port 22'));
  });

  test('fetches and normalizes models from an OpenAI-compatible API', () async {
    late http.Request captured;
    final service = AiService(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'model-z'},
              {'id': 'model-a'},
              {'id': 'model-z'},
            ],
          }),
          200,
        );
      }),
    );

    final models = await service.fetchModels(
      endpoint: 'https://ai.example.com/v1/',
      apiKey: 'secret',
    );

    expect(captured.url.toString(), 'https://ai.example.com/v1/models');
    expect(captured.headers['authorization'], 'Bearer secret');
    expect(models, ['model-a', 'model-z']);
  });

  test('plain text replies from compatible providers remain usable', () async {
    final service = AiService(
      client: MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(jsonEncode({
            'choices': [
              {
                'message': {'content': '目前不需要执行命令。'},
              },
            ],
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );

    final reply = await service.sendMessage(
      request: '现在安全吗？',
      history: const [],
      settings: const AppSettings(),
      apiKey: 'secret',
      hostSummary: 'root@example.com:2222',
    );

    expect(reply.content, '目前不需要执行命令。');
    expect(reply.command, isNull);
  });

  test('chat API keeps only the latest 30 history messages', () async {
    late Map<String, dynamic> requestBody;
    final service = AiService(
      client: MockClient((request) async {
        requestBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({'message': '完成'}),
                },
              },
            ],
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final history = List<AiChatMessage>.generate(
      35,
      (index) => AiChatMessage(
        role: index.isEven ? AiChatRole.user : AiChatRole.assistant,
        content: 'history-$index',
      ),
    );

    await service.sendMessage(
      request: 'current-request',
      history: history,
      settings: const AppSettings(),
      apiKey: 'secret',
      hostSummary: 'root@example.com:2222',
    );

    final messages = (requestBody['messages'] as List).cast<Map>();
    final historyMessages = messages.where(
      (message) => message['content'].toString().startsWith('history-'),
    );
    expect(historyMessages, hasLength(30));
    expect(messages.any((message) => message['content'] == 'history-4'), false);
    expect(messages.any((message) => message['content'] == 'history-5'), true);
    expect(messages.last['content'], 'current-request');
  });
}
