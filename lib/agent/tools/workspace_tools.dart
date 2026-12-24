import '../../workspace/file_tools.dart';
import '../results.dart';
import '../tool.dart';

/// 工作区里的四件文件工具（read、write、edit、bash），与建应用的一边共用 [FileTools]。
/// 只动工作区里的文件，不碰学校系统，不过授权关。
sealed class _FileTool extends AgentTool {
  const _FileTool();

  FileAction get action;

  @override
  Set<String> get sites => const {'workspace'};

  @override
  bool get writes => action != FileAction.read;

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => FileTopic(
        action,
        switch (action) {
          FileAction.bash => _text(args.raw['description']) ?? _text(args.raw['command']),
          _ => _text(args.raw['path']),
        },
      );

  static String? _text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;

  Future<FileToolResult> call(FileTools files, Map<String, Object?> args);

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final workspace = context.workspace ?? (throw const ToolUnavailable('这里没有工作区，文件工具用不了。'));
    final FileToolResult result;
    try {
      result = await call(await workspace.files(), args.raw);
    } on FileToolError catch (e) {
      // 路径不对、只读、文件不在：原话交回模型，不加「参数有误」。
      throw ToolUnavailable(e.message);
    }
    return ToolOutput(data: result.text);
  }
}

class WorkspaceReadTool extends _FileTool {
  const WorkspaceReadTool();

  @override
  FileAction get action => FileAction.read;

  @override
  String get name => FileTools.readName;

  @override
  String get description => FileTools.readDescription;

  @override
  Map<String, Object?> get parameters => FileTools.readParameters;

  @override
  Future<FileToolResult> call(FileTools files, Map<String, Object?> args) => files.read(args);
}

class WorkspaceWriteTool extends _FileTool {
  const WorkspaceWriteTool();

  @override
  FileAction get action => FileAction.write;

  @override
  String get name => FileTools.writeName;

  @override
  String get description => FileTools.writeDescription;

  @override
  Map<String, Object?> get parameters => FileTools.writeParameters;

  @override
  Future<FileToolResult> call(FileTools files, Map<String, Object?> args) => files.write(args);
}

class WorkspaceEditTool extends _FileTool {
  const WorkspaceEditTool();

  @override
  FileAction get action => FileAction.edit;

  @override
  String get name => FileTools.editName;

  @override
  String get description => FileTools.editDescription;

  @override
  Map<String, Object?> get parameters => FileTools.editParameters;

  @override
  Future<FileToolResult> call(FileTools files, Map<String, Object?> args) => files.edit(args);
}

class WorkspaceBashTool extends _FileTool {
  const WorkspaceBashTool();

  @override
  FileAction get action => FileAction.bash;

  @override
  String get name => FileTools.bashName;

  @override
  String get description => FileTools.bashDescription;

  @override
  Map<String, Object?> get parameters => FileTools.bashParameters;

  @override
  Future<FileToolResult> call(FileTools files, Map<String, Object?> args) => files.bash(args);
}

/// 工作区的四件工具，顺序固定。
const workspaceTools = [WorkspaceReadTool(), WorkspaceWriteTool(), WorkspaceEditTool(), WorkspaceBashTool()];
