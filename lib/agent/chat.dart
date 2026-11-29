/// 与模型服务往来的消息，照 OpenAI Chat Completions 的形状。
///
/// 只放这一套格式要的字段。别家的扩展（推理过程 `reasoning_content` 之类）收到时
/// 不留，发出去的历史里也不带：多数兼容服务不认这些字段，带上反而报 400。
library;

import 'dart:convert';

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
}

enum ChatRole { system, user, assistant, tool }

class ChatMessage {
  const ChatMessage._(this.role, this.content, {this.toolCalls = const [], this.toolCallId});

  const ChatMessage.system(String content) : this._(ChatRole.system, content);
  const ChatMessage.user(String content) : this._(ChatRole.user, content);

  /// 模型的一次回复：一段话，或者一组工具调用，或者两者都有。
  const ChatMessage.assistant(String content, {List<ToolCall> toolCalls = const []})
      : this._(ChatRole.assistant, content, toolCalls: toolCalls);

  /// 一次工具调用的结果，[content] 是 JSON 文本。
  const ChatMessage.tool({required String callId, required String content})
      : this._(ChatRole.tool, content, toolCallId: callId);

  final ChatRole role;
  final String content;
  final List<ToolCall> toolCalls;
  final String? toolCallId;

  Map<String, Object?> toJson() => {
        'role': role.name,
        // 只有工具调用、没有正文的回复，content 按规范给 null；有的服务不收空串。
        'content': role == ChatRole.assistant && content.isEmpty && toolCalls.isNotEmpty ? null : content,
        if (toolCalls.isNotEmpty) 'tool_calls': [for (final c in toolCalls) c.toJson()],
        'tool_call_id': ?toolCallId,
      };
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
