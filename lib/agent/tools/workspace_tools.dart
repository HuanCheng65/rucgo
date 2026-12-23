import '../../workspace/file_tools.dart';
import '../results.dart';
import '../tool.dart';

/// 工作区里的四件文件工具（read、write、edit、bash），与建应用的一边共用 [FileTools]，
/// 说明按助手这一边写。只动工作区里的文件，不碰学校系统，不过授权关。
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
  String get description => '''
读取工作区中的一个文件，返回内容带行号。每次最多 2000 行或 50 KB；没有读完时，结果会给出继续读取的 offset。''';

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
  String get description => '''
在 /work 中写入一个文件。文件不存在时新建，已存在时整个覆盖。只修改一部分时用 edit。''';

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
  String get description => '''
替换 /work 中一个文件的部分内容，可以一次替换多处。
每个 oldText 必须与原文逐字一致，并且在文件中只出现一次。各处不能重叠，相邻的修改合并为一处。''';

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
  String get description => '''
在工作区中运行 bash 命令，当前目录是 /work。可以使用 ls、cat、grep、rg、sed、awk、jq、find、sort、wc、diff。没有 python、node 和网络；计算用 run_code。
输出过长时只返回开头，需要全部内容时重定向到文件，再用 read 读取。''';

  @override
  Map<String, Object?> get parameters => FileTools.bashParameters;

  @override
  Future<FileToolResult> call(FileTools files, Map<String, Object?> args) => files.bash(args);
}

/// 工作区的四件工具，顺序固定。
const workspaceTools = [WorkspaceReadTool(), WorkspaceWriteTool(), WorkspaceEditTool(), WorkspaceBashTool()];
