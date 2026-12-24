import 'package:dwo_desktop/features/shell/model/chat_models.dart';

/// Session messages now travel as tools inside [ShellChatToolGroup]. Tests
/// still need to inspect them regardless of whether they are a standalone
/// block or a grouped tool.
extension SessionMessageBlocks on Iterable<ShellChatBlock> {
  Iterable<ShellChatSessionMessage> get sessionMessages sync* {
    for (final block in this) {
      if (block is ShellChatSessionMessage) {
        yield block;
      } else if (block is ShellChatToolGroup) {
        for (final tool in block.tools) {
          if (tool is ShellChatSessionMessageTool) {
            yield tool.message;
          }
        }
      }
    }
  }
}
