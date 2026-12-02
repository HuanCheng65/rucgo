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

class ChatMessage {
  const ChatMessage._(this.role, this.content, {this.toolCalls = const [], this.toolCallId, this.reasoning = ''});

  const ChatMessage.system(String content) : this._(ChatRole.system, content);
  const ChatMessage.user(String content) : this._(ChatRole.user, content);

  /// 模型的一次回复：一段话，或者一组工具调用，或者两者都有。思考模式的模型还带着
  /// 这一次的推理过程 [reasoning]。
  const ChatMessage.assistant(String content, {List<ToolCall> toolCalls = const [], String reasoning = ''})
      : this._(ChatRole.assistant, content, toolCalls: toolCalls, reasoning: reasoning);

  /// 一次工具调用的结果，[content] 是 JSON 文本。
  const ChatMessage.tool({required String callId, required String content})
      : this._(ChatRole.tool, content, toolCallId: callId);

  final ChatRole role;
  final String content;
  final List<ToolCall> toolCalls;
  final String? toolCallId;

  /// 模型这一次回复的推理过程，没有就是空串。
  final String reasoning;

  /// [withReasoning] 为真时带上推理过程（有的话）。
  Map<String, Object?> toJson({bool withReasoning = false}) => {
        'role': role.name,
        // 只有工具调用、没有正文的回复，content 按规范给 null；有的服务不收空串。
        'content': role == ChatRole.assistant && content.isEmpty && toolCalls.isNotEmpty ? null : content,
        if (toolCalls.isNotEmpty) 'tool_calls': [for (final c in toolCalls) c.toJson()],
        'tool_call_id': ?toolCallId,
        if (withReasoning && reasoning.isNotEmpty) 'reasoning_content': reasoning,
      };

  /// 读存下的一条（`toJson(withReasoning: true)` 写的）：自动任务的对话存在本机，下一次
  /// 唤醒原样接着发，前缀缓存才命中。
  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage._(
        ChatRole.values.byName(json['role'] as String),
        json['content'] as String? ?? '',
        toolCalls: [for (final c in json['tool_calls'] as List? ?? const []) ToolCall.fromJson(c as Map<String, dynamic>)],
        toolCallId: json['tool_call_id'] as String?,
        reasoning: json['reasoning_content'] as String? ?? '',
      );
}

/// 发给模型的一个工具的说明。
class ToolSpec {
  const ToolSpec({required this.name, required this.description, required this.parameters});

  final String name;
  final String description;

  /// 参数的 JSON Schema。
  final Map<String, Object?> parameters;

  Map<String, Object?> toJson() => {
        'type': 'function',
        'function': {'name': name, 'description': description, 'parameters': parameters},
      };
}

/// 把工具结果编成发回模型的文本。中文不转义：省字数，也方便调试时直接读。
String encodeToolResult(Object? value) => const JsonEncoder().convert(value);
