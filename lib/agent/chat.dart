/// 与模型服务往来的消息，照 OpenAI Chat Completions 的形状。
///
/// 只放这一套格式要的字段，外加一个推理过程 `reasoning_content`：它收到时留着，发
/// 出去时只给要它的服务（见 [LlmConfig.echoesReasoning]）。多数兼容服务不认这个
/// 字段，带上反而报 400；而 DeepSeek 的思考模式在带工具的请求里少了它也报 400。
library;

import 'dart:convert';

import 'llm_client.dart';

/// 模型要求调用的一个工具。
class ToolCall {
  const ToolCall({required this.id, required this.name, required this.arguments});

  /// 服务端给的调用标识，回传结果时原样带上。
  final String id;
  final String name;

  /// 参数，是一段 JSON 文本，原样保存：回传历史时要一字不差地发回去。
  final String arguments;

  Map<String, Object?> toJson() => {
        'id': id,
        'type': 'function',
        'function': {'name': name, 'arguments': arguments},
      };

  factory ToolCall.fromJson(Map<String, dynamic> json) {
    final function = json['function'] as Map<String, dynamic>;
    return ToolCall(id: json['id'] as String, name: function['name'] as String, arguments: function['arguments'] as String);
  }
}

enum ChatRole { system, user, assistant, tool }

/// 一条消息里的一段：文字或图片。只有 App 附图的那条（[ChatMessage.attached]）分段。
sealed class ChatPart {
  const ChatPart();

  Map<String, Object?> toJson();

  static ChatPart fromJson(Map<String, dynamic> json) => switch (json['type']) {
        'text' => TextPart(json['text'] as String),
        'image_url' => ImagePart((json['image_url'] as Map<String, dynamic>)['url'] as String),
        final type => throw FormatException('消息里有认不出的一段：$type'),
      };
}

class TextPart extends ChatPart {
  const TextPart(this.text);

  final String text;

  @override
  Map<String, Object?> toJson() => {'type': 'text', 'text': text};
}

/// 一张图，[url] 是 `data:image/jpeg;base64,…`。
class ImagePart extends ChatPart {
  const ImagePart(this.url);

  final String url;

  @override
  Map<String, Object?> toJson() => {
        'type': 'image_url',
        'image_url': {'url': url},
      };
}

class ChatMessage {
  const ChatMessage._(
    this.role,
    this.content, {
    this.toolCalls = const [],
    this.toolCallId,
    this.reasoning = '',
    this.parts = const [],
  });

  const ChatMessage.system(String content) : this._(ChatRole.system, content);
  const ChatMessage.user(String content) : this._(ChatRole.user, content);

  /// App 附图的一条：工具读到的图片，补在工具结果后面（工具结果只能是文字）；设置页
  /// 测试看图能力时也用它发那张小图。以用户的身份发出，但不是用户说的话，文字段里写明
  /// 了；切分对话、算「一问」时不算它。
  ChatMessage.attached(List<ChatPart> parts)
      : this._(ChatRole.user, [for (final p in parts) if (p is TextPart) p.text].join('\n'), parts: parts);

  /// 模型的一次回复：一段话，或者一组工具调用，或者两者都有。思考模式的模型还带着
  /// 这一次的推理过程 [reasoning]。
  const ChatMessage.assistant(String content, {List<ToolCall> toolCalls = const [], String reasoning = ''})
      : this._(ChatRole.assistant, content, toolCalls: toolCalls, reasoning: reasoning);

  /// 一次工具调用的结果，[content] 是 JSON 文本。
  const ChatMessage.tool({required String callId, required String content})
      : this._(ChatRole.tool, content, toolCallId: callId);

  final ChatRole role;

  /// 文字。分段的消息是各文字段连起来。
  final String content;
  final List<ToolCall> toolCalls;
  final String? toolCallId;

  /// 模型这一次回复的推理过程，没有就是空串。
  final String reasoning;

  /// 分段的内容，只有 [ChatMessage.attached] 有；其余为空，内容就是 [content]。
  final List<ChatPart> parts;

  /// App 附图的那条，见 [ChatMessage.attached]。
  bool get attached => parts.isNotEmpty;

  /// 带着几张图。
  int get images => parts.whereType<ImagePart>().length;

  /// 去掉图片的样子：模型看不了图时发它。图片的位置换成一句说明，文字段原样。
  ChatMessage withoutImages() => images == 0
      ? this
      : ChatMessage.attached([
          for (final p in parts) p is ImagePart ? const TextPart(imageWithheld) : p,
        ]);

  /// 模型看不了图时，图片的位置写的那句话。
  static const imageWithheld = '（当前模型看不了图片，这张图没有附上。要用户自己看时，在句末标上它的编号。）';

  /// [withReasoning] 为真时带上推理过程（有的话）。带图的那条 content 是分段的数组，
  /// 只有文字的那条照常是一个字符串（有的服务不收数组）。
  Map<String, Object?> toJson({bool withReasoning = false}) => {
        'role': role.name,
        // 只有工具调用、没有正文的回复，content 按规范给 null；有的服务不收空串。
        'content': images > 0
            ? [for (final p in parts) p.toJson()]
            : role == ChatRole.assistant && content.isEmpty && toolCalls.isNotEmpty
                ? null
                : content,
        if (toolCalls.isNotEmpty) 'tool_calls': [for (final c in toolCalls) c.toJson()],
        'tool_call_id': ?toolCallId,
        if (withReasoning && reasoning.isNotEmpty) 'reasoning_content': reasoning,
      };

  /// 读存下的一条（`toJson(withReasoning: true)` 写的）：自动任务的对话存在本机，下一次
  /// 唤醒原样接着发，前缀缓存才命中。
  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final role = ChatRole.values.byName(json['role'] as String);
    if (json['content'] case final List<dynamic> parts) {
      if (role != ChatRole.user) throw FormatException('只有 App 附图的那条消息是分段的，这条是 ${role.name}');
      return ChatMessage.attached([for (final p in parts) ChatPart.fromJson(p as Map<String, dynamic>)]);
    }
    return ChatMessage._(
      role,
      json['content'] as String? ?? '',
      toolCalls: [for (final c in json['tool_calls'] as List? ?? const []) ToolCall.fromJson(c as Map<String, dynamic>)],
      toolCallId: json['tool_call_id'] as String?,
      reasoning: json['reasoning_content'] as String? ?? '',
    );
  }
}

/// 发出去的样子：相连的几条用户身份的消息并成一条。附图的那条（[ChatMessage.attached]）
/// 刚记下这一问就被停下或出错时，下一问会紧接在它后面；两条用户消息相连，DeepSeek
/// 一类的服务报 400。只改发出去的请求，存下的记录不动；同一份记录每次并出来一样，
/// 前缀缓存照样命中。
List<ChatMessage> joinUserRuns(List<ChatMessage> messages) {
  final out = <ChatMessage>[];
  for (final m in messages) {
    final last = out.lastOrNull;
    if (last == null || last.role != ChatRole.user || m.role != ChatRole.user) {
      out.add(m);
      continue;
    }
    List<ChatPart> parts(ChatMessage x) => x.attached ? x.parts : [TextPart(x.content)];
    out.last = last.attached || m.attached
        ? ChatMessage.attached([...parts(last), ...parts(m)])
        : ChatMessage.user('${last.content}\n\n${m.content}');
  }
  return out;
}

/// 要模型的回答本身是 JSON（接口原生的结构化输出，`response_format`）。不是每家都支持，
/// 用哪一种由对话循环按记下的档位决定（见 `RunOutput`）。
sealed class ResponseFormat {
  const ResponseFormat();

  Map<String, Object?> toJson();
}

/// 按 JSON Schema 约束（strict）。
class JsonSchemaFormat extends ResponseFormat {
  const JsonSchemaFormat(this.schema, {this.name = 'output'});

  final Map<String, Object?> schema;
  final String name;

  @override
  Map<String, Object?> toJson() => {
        'type': 'json_schema',
        'json_schema': {'name': name, 'strict': true, 'schema': strictSchema(schema)},
      };

  /// strict 模式的要求：每层对象不许多字段、字段全列为必填，原本可选的改成可以是 null。
  static Map<String, Object?> strictSchema(Map<String, Object?> schema) {
    Map<String, Object?> walk(Map<String, Object?> s, {bool nullable = false}) {
      final out = {...s};
      if (s['properties'] case final Map props) {
        final required = {...?(s['required'] as List?)};
        out['properties'] = {
          for (final MapEntry(:key, :value) in props.entries)
            key: walk((value as Map).cast<String, Object?>(), nullable: !required.contains(key)),
        };
        out['required'] = [...props.keys];
        out['additionalProperties'] = false;
      }
      if (s['items'] case final Map items) out['items'] = walk(items.cast<String, Object?>());
      if (nullable) {
        if (s['type'] case final String type) out['type'] = [type, 'null'];
      }
      return out;
    }

    return walk(schema);
  }
}

/// 只保证是 JSON（`json_object`），形状靠说明。
class JsonObjectFormat extends ResponseFormat {
  const JsonObjectFormat();

  @override
  Map<String, Object?> toJson() => const {'type': 'json_object'};
}

/// 发给模型的一个工具的说明。
class ToolSpec {
  const ToolSpec({required this.name, required this.description, required this.parameters, this.returns});

  final String name;
  final String description;

  /// 返回结构，TypeScript 写法。不发给模型服务，只由 find_tools 交给模型，让它在
  /// run_code 里知道结果有哪些字段。
  final String? returns;

  /// 参数的 JSON Schema。
  final Map<String, Object?> parameters;

  Map<String, Object?> toJson() => {
        'type': 'function',
        'function': {'name': name, 'description': description, 'parameters': parameters},
      };
}

/// 把工具结果编成发回模型的文本。中文不转义：省字数，也方便调试时直接读。
String encodeToolResult(Object? value) => const JsonEncoder().convert(value);
