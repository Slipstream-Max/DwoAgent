import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pasteboard/pasteboard.dart';

import '../../../l10n/dwo_l10n.dart';

/// 输入条「外面那个世界」：剪贴板里有什么、用户在文件对话框里挑了哪些文件。
///
/// 单抽一层是为了**可换**：真机上是 `pasteboard`（读图片 / 文件）+ `file_selector`
/// （系统对话框），单测里换一个假的就能把「粘贴图片 / 插入文件」整条路走通，
/// 不用去 mock 平台通道。
class ComposerIo {
  const ComposerIo();

  /// 剪贴板里能当附件用的东西：图片字节 + 文件路径。
  ///
  /// Windows 的原生剪贴板通道**只认纯文本**（`Clipboard.getData` 遇到别的格式直接
  /// 报错），图片和文件得靠 `pasteboard` —— 它读的正是 CF_DIB / CF_HDROP 这两种。
  ///
  /// **有文件就只认文件**：Windows 上复制一个文件时，剪贴板里常常还躺着一张预览
  /// 位图（CF_DIB），两个都挂会一次挂出两份；而图片文件本身按后缀就能当图片挂
  /// （照样带缩略图），信息一点没少。截图 / 网页里复制的图没有 CF_HDROP，走图片
  /// 那一支。
  Future<({Uint8List? image, List<String> files})> clipboard() async {
    final files = await clipboardFiles();
    if (files.isNotEmpty) return (image: null, files: files);
    return (image: await clipboardImage(), files: const <String>[]);
  }

  /// 剪贴板里的文件（Windows 走 CF_HDROP）。
  ///
  /// 和 [clipboardImage] 一起是这一层的两个口子：单测换掉这两个就够，`clipboard()`
  /// 里那条「有文件就只认文件」的策略跟着被测到。
  ///
  /// 读不到就当空的：没这个格式、平台上没实现这个插件、读一半出错 —— 都不该让粘贴
  /// 这条路崩掉（那时文本粘贴那条路照样能走）。注意 `flutter test` 里**不会**走到
  /// 这个兜底 —— 那条通道没人应答，`await` 会一直挂着（不抛异常），所以单测得把
  /// `ComposerIo` 换成假的。
  Future<List<String>> clipboardFiles() async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await Pasteboard.files();
      } catch (_) {
        // Windows 的剪贴板随时可能被别的进程占着（`OpenClipboard` 会失败），这种
        // 失败是**瞬时**的：隔一会儿再问，别当成「剪贴板里没文件」——不然会掉到
        // 图片那一支去，把上一次复制留下的预览位图挂上来。
        if (attempt >= 2) return const <String>[];
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
    }
  }

  /// 剪贴板里的图。
  ///
  /// **Windows 上拿回来的是 BMP**（`pasteboard` 把 CF_DIB 落成一个临时 bmp 文件再读
  /// 回来），macOS / Linux 是 PNG。Composer 在注册附件前将 BMP 转成 PNG 并压缩
  /// 大图，避免在草稿和请求里保留原始位图。
  Future<Uint8List?> clipboardImage() async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await Pasteboard.image;
      } catch (_) {
        // 同上：被占着就再问两次，别把「读不到」当成「没有图」。
        if (attempt >= 2) return null;
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
    }
  }

  /// 原生「文件或文件夹」选择器通道（Windows / macOS）。
  ///
  /// - Windows：现代 `IFileOpenDialog` 没有「文件和文件夹混选」模式，runner 给
  ///   对话框加了一颗「选择文件夹」按钮：普通情况多选文件，点该按钮返回当前目录
  ///   或所选文件夹。
  /// - macOS：`NSOpenPanel` 原生支持 `canChooseFiles` 与 `canChooseDirectories`
  ///   同时开启，可直接混选文件与文件夹。
  static const _pathPicker = MethodChannel('dwo/path_picker');

  /// 开这个选择器；取消返回空列表。
  ///
  /// 未实现该通道的平台（如 Linux）退回系统文件对话框（只能选文件；文件夹走
  /// 拖拽）。
  Future<List<String>> pickPaths({bool allowFolders = true}) async {
    try {
      final picked = await _pathPicker.invokeMethod<List<Object?>>(
        'pickPaths',
        {
          'title': DwoL10n.translate(allowFolders ? '添加文件或文件夹' : '添加文件'),
          'folderButton': DwoL10n.translate('选择文件夹'),
          'folders': allowFolders,
        },
      );
      return [
        for (final item in picked ?? const <Object?>[])
          if (item is String && item.isNotEmpty) item,
      ];
    } on MissingPluginException {
      return _pickFilesFallback();
    } catch (_) {
      return const [];
    }
  }

  Future<List<String>> _pickFilesFallback() async {
    try {
      final files = await openFiles(
        acceptedTypeGroups: <XTypeGroup>[
          XTypeGroup(label: DwoL10n.translate('所有文件')),
        ],
      );
      return [for (final file in files) file.path];
    } catch (_) {
      return const [];
    }
  }
}

final composerIoProvider = Provider<ComposerIo>((ref) => const ComposerIo());
