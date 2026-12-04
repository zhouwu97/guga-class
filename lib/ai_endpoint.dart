import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'ios.dart';

/// 自定义 AI 接口只编进 Google Play 版：
/// `--dart-define=GUGA_AI_ENDPOINT=true`。国内版不带这个定义，
/// 依赖它的分支在编译期整段去掉，包里没有调用模型的代码。
const aiEndpointEnabled = bool.fromEnvironment('GUGA_AI_ENDPOINT');

typedef AiEndpoint = ({String url, String model, String key});

const _vault = FlutterSecureStorage(
  aOptions: AndroidOptions(encryptedSharedPreferences: true),
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);
const _vaultKey = 'ai.endpoint';

Future<AiEndpoint?> loadAiEndpoint() async {
  final raw = await _vault.read(key: _vaultKey);
  if (raw == null) return null;
  final m = jsonDecode(raw) as Map<String, dynamic>;
  return (
    url: m['url'] as String,
    model: m['model'] as String,
    key: m['key'] as String,
  );
}

/// 用户可以填基础地址（…/v1）或完整地址（…/chat/completions）。
Uri chatCompletionsUri(String url) {
  final base = url.trim().replaceFirst(RegExp(r'/+$'), '');
  return Uri.parse(
    base.endsWith('/chat/completions') ? base : '$base/chat/completions',
  );
}

/// 按 OpenAI 兼容格式发一次对话，返回模型回复的文字。
/// 图片以 data URL 内嵌；没有图片时只发文字，纯文本模型也能用。
/// [client] 由页面持有，离开页面时强制关闭即可中断请求。
Future<String> askAiEndpoint(
  HttpClient client,
  AiEndpoint e,
  String prompt, {
  List<int>? image,
  String mime = 'image/jpeg',
}) async {
  try {
    return await () async {
      final req = await client.postUrl(chatCompletionsUri(e.url));
      req.headers.contentType = ContentType.json;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${e.key}');
      req.add(
        utf8.encode(
          jsonEncode({
            'model': e.model,
            'messages': [
              {
                'role': 'user',
                'content': image == null
                    ? prompt
                    : [
                        {'type': 'text', 'text': prompt},
                        {
                          'type': 'image_url',
                          'image_url': {
                            'url': 'data:$mime;base64,${base64Encode(image)}',
                          },
                        },
                      ],
              },
            ],
          }),
        ),
      );
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      Object? data;
      try {
        data = jsonDecode(body);
      } on FormatException {
        data = null;
      }
      if (res.statusCode != 200) {
        final message = switch (data) {
          {'error': {'message': final String m}} => m,
          {'error': final String m} => m,
          _ => body.length > 200 ? body.substring(0, 200) : body,
        };
        throw AiEndpointException(switch (res.statusCode) {
          401 || 403 => '接口拒绝了密钥（${res.statusCode}）：$message',
          404 => '接口地址或模型名不对（404）：$message',
          429 => '接口额度用完或请求太频繁（429）：$message',
          _ => '接口返回 ${res.statusCode}：$message',
        });
      }
      // 少数兼容接口把内容拆成多段 {type: text}。
      final content = switch (data) {
        {'choices': [{'message': {'content': final String c}}, ...]} => c,
        {'choices': [{'message': {'content': final List parts}}, ...]} =>
          parts.map((p) => p is Map ? p['text'] ?? '' : '').join(),
        _ => null,
      };
      if (content == null || content.trim().isEmpty) {
        throw const AiEndpointException('接口没有返回文字，请确认模型支持识图');
      }
      return content;
    }().timeout(const Duration(seconds: 120));
  } on TimeoutException {
    throw const AiEndpointException('接口两分钟没有回复，请稍后重试或换个模型');
  } on SocketException {
    throw const AiEndpointException('连不上接口，请检查网络和接口地址');
  } on HandshakeException {
    throw const AiEndpointException('接口的 HTTPS 证书无效');
  }
}

class AiEndpointException implements Exception {
  const AiEndpointException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 接口设置：地址、模型、密钥都存进 Keystore / Keychain，不进课表导出。
/// 返回保存后的配置；清除时返回 null 并带上 `cleared`。
class AiEndpointPage extends StatefulWidget {
  const AiEndpointPage(this.old, {super.key});
  final AiEndpoint? old;
  @override
  State<AiEndpointPage> createState() => _AiEndpointState();
}

class _AiEndpointState extends State<AiEndpointPage> {
  late final url = TextEditingController(text: widget.old?.url);
  late final model = TextEditingController(text: widget.old?.model);
  late final key = TextEditingController(text: widget.old?.key);
  String? error;

  @override
  void dispose() {
    url.dispose();
    model.dispose();
    key.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    final uri = Uri.tryParse(url.text.trim());
    final String? problem;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      problem = '请填写以 https:// 开头的接口地址';
    } else if (model.text.trim().isEmpty) {
      problem = '请填写模型名';
    } else if (key.text.trim().isEmpty) {
      problem = '请填写 API Key';
    } else {
      final AiEndpoint saved = (
        url: url.text.trim(),
        model: model.text.trim(),
        key: key.text.trim(),
      );
      await _vault.write(
        key: _vaultKey,
        value: jsonEncode({
          'url': saved.url,
          'model': saved.model,
          'key': saved.key,
        }),
      );
      if (mounted) Navigator.pop(context, (endpoint: saved));
      return;
    }
    setState(() => error = problem);
  }

  Future<void> clear() async {
    await _vault.delete(key: _vaultKey);
    if (mounted) Navigator.pop(context, (endpoint: null));
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    const fieldPadding = EdgeInsets.symmetric(horizontal: 16, vertical: 7);
    final labelStyle = TextStyle(
      fontSize: 16.5,
      height: 1.25,
      color: Theme.of(context).colorScheme.onSurface,
    );
    return Scaffold(
      backgroundColor: ios.page,
      appBar: AppBar(
        title: const Text('AI 接口'),
        backgroundColor: ios.page,
        actions: [IosTextButton('保存', onPressed: submit)],
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 16),
        children: [
          IosGroup(
            footer:
                '填写兼容 OpenAI 格式的接口，例如 OpenAI、Gemini、OpenRouter 或其他服务商；识别截图需要支持图片的模型。'
                '密钥只存在本机的系统安全存储，识别时图片从手机直接发给这个接口，不经过咕嘎。',
            children: [
              CupertinoTextFormFieldRow(
                key: const ValueKey('guga-ai-url'),
                controller: url,
                prefix: Text('接口地址', style: labelStyle),
                placeholder: 'https://api.openai.com/v1',
                padding: fieldPadding,
                textAlign: TextAlign.end,
                keyboardType: TextInputType.url,
                autocorrect: false,
                textInputAction: TextInputAction.next,
              ),
              CupertinoTextFormFieldRow(
                key: const ValueKey('guga-ai-model'),
                controller: model,
                prefix: Text('模型', style: labelStyle),
                placeholder: '支持识图的模型名',
                padding: fieldPadding,
                textAlign: TextAlign.end,
                autocorrect: false,
                textInputAction: TextInputAction.next,
              ),
              CupertinoTextFormFieldRow(
                key: const ValueKey('guga-ai-key'),
                controller: key,
                prefix: Text('API Key', style: labelStyle),
                placeholder: 'sk-…',
                padding: fieldPadding,
                textAlign: TextAlign.end,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
              ),
            ],
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (widget.old != null)
            Padding(
              padding: const EdgeInsets.only(top: 28),
              child: IosGroup(
                children: [
                  IosRow(
                    title: '清除接口设置',
                    titleColor: Theme.of(context).colorScheme.error,
                    onTap: clear,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
