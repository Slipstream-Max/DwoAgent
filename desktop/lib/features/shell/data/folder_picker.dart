import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 系统「选择文件夹」对话框。
///
/// 单抽一层是为了**可换**（和 `ComposerIo` 同一套路）：真机上是 `file_selector`
/// 的原生目录对话框，单测里换一个假的就能把「浏览 → 目录名带进名称」整条路走通，
/// 不用去 mock 平台通道。
///
/// 取消、插件缺席（`flutter test` 里那条通道没人应答）、调用出错 —— 一律回
/// `null`，调用方按「什么都没发生」处理。
class FolderPicker {
  const FolderPicker();

  /// 开对话框挑一个目录，返回它的路径。
  ///
  /// [initialDirectory]：对话框打开时显示哪个目录（调用方把「位置」栏里填着的
  /// 给进来）。Windows 的原生实现解析不了这个路径（不存在 / 不是绝对路径）就
  /// 当没给、退回系统默认位置 —— 调用方不用先判它存不存在。
  Future<String?> pickFolder({String? initialDirectory}) async {
    try {
      return await getDirectoryPath(initialDirectory: initialDirectory);
    } catch (_) {
      return null;
    }
  }
}

final folderPickerProvider = Provider<FolderPicker>(
  (ref) => const FolderPicker(),
);

/// 系统「选择文件」对话框。
///
/// 和 [FolderPicker] 分开是因为两个对话框的返回类型不一样（目录 / 单个文件），
/// 测试里也能各换各的假实现：`添加规则文件` 只走这一条。
class FilePicker {
  const FilePicker();

  /// 开对话框挑一个文件，返回它的路径。
  ///
  /// [initialDirectory]：对话框打开时显示哪个目录；Windows 原生实现解析不了
  /// （不存在 / 不是绝对路径）就当没给，退回系统默认位置。
  Future<String?> pickFile({String? initialDirectory}) async {
    try {
      final file = await openFile(initialDirectory: initialDirectory);
      return file?.path;
    } catch (_) {
      return null;
    }
  }
}

final filePickerProvider = Provider<FilePicker>((ref) => const FilePicker());
