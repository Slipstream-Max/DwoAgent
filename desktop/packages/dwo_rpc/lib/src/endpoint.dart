part of '../dwo_rpc.dart';

/// Per-user local IPC endpoint, runtime directory and instance-lock path.
///
/// These are the Dart mirror of Rust `dwo-ipc` (`crates/dwo-ipc/src/endpoint.rs`):
///
/// | platform | endpoint | lock |
/// | --- | --- | --- |
/// | Windows | `\\.\pipe\dwoagent-<fnv1a64(sid)>` | `%LOCALAPPDATA%\DwoAgent\run\dwoagent.lock` |
/// | Linux | `$XDG_RUNTIME_DIR/dwoagent/dwoagent.sock` | `<runtime dir>/dwoagent.lock` |
/// | Linux, no private `XDG_RUNTIME_DIR` | `/tmp/dwoagent-<uid>/dwoagent.sock` | same directory |
/// | macOS | `<per-user temp>/dwoagent/dwoagent.sock` | same directory |
///
/// The user identity comes from the OS - the process token's user SID on
/// Windows, `getuid` on Unix - and never from `USER`/`USERNAME`, which any
/// parent process can rewrite. No `whoami`/`id` subprocess is started: the
/// bindings below call the same kernel APIs the daemon uses.
///
/// On Windows the name carries the FNV-1a 64 digest of the token user SID
/// rather than the SID itself: short, stable, and it keeps a security
/// identifier out of pipe lists, logs and the UI. The name is not a secret -
/// the DACL protects the pipe.
///
/// Identity failures fail closed: [localEndpoint] throws instead of inventing a
/// name another account could own. Directory ownership, symlinks and the
/// socket's `0600` mode are enforced by the daemon; this side selects the
/// identical path and verifies the owner with a layout-independent kernel query
/// where the platform offers one.
class DwoEndpoint {
  const DwoEndpoint._();

  /// Directory the daemon owns below the platform runtime base.
  static const String appDirectory = 'dwoagent';
  static const String socketFileName = 'dwoagent.sock';
  static const String lockFileName = 'dwoagent.lock';
  static const String _windowsDataDirectory = 'DwoAgent';
  static const String _windowsRunDirectory = 'run';
  static const String _windowsPipePrefix = r'\\.\pipe\dwoagent-';

  /// `0o077`: nothing for group or other. Dart has no octal literals, and
  /// `0x077` would wrongly include the owner-execute bit.
  static const int _groupOrOtherMask = 0x3F;

  /// Endpoint the local daemon listens on for the current OS user.
  ///
  /// Throws a [StateError] when the OS identity cannot be read: there is no
  /// safe shared name to fall back to.
  static String localEndpoint() => Platform.isWindows
      ? '$_windowsPipePrefix${_windowsUserKeyOrThrow()}'
      : _join(localRuntimeDir(), socketFileName);

  /// [localEndpoint] that returns `null` instead of throwing, for diagnostics.
  static String? tryLocalEndpoint() {
    try {
      return localEndpoint();
    } on StateError {
      return null;
    }
  }

  /// Kernel lock the daemon holds; exposed so the desktop can show the same
  /// path as `dwo daemon status`.
  static String localLockPath() => _join(localRuntimeDir(), lockFileName);

  /// User-private directory shared by the socket and the lock.
  static String localRuntimeDir() {
    if (Platform.isWindows) {
      final localAppData = _EpWin32.localAppData;
      return resolveWindowsRuntimeDir(
        localAppData: localAppData,
        systemTemp: Directory.systemTemp.path,
        userKey: localAppData == null ? _windowsUserKeyOrThrow() : null,
      );
    }
    return resolveUnixRuntimeDir(
      uid: _EpPosix.uid,
      xdgRuntimeDir: Platform.environment['XDG_RUNTIME_DIR'],
      userTemp: Platform.isMacOS ? _EpPosix.darwinUserTemp() : null,
      systemTemp: Directory.systemTemp.path,
    );
  }

  /// Stable, non-secret identity key: the FNV-1a 64 hash of the token user SID
  /// on Windows, the uid on Unix. `null` when Windows cannot read the SID.
  static String? userKey() =>
      Platform.isWindows ? _windowsUserKey() : _EpPosix.uid.toString();

  /// `true` when [mode] (a POSIX permission mask) grants nothing to group or
  /// other. Equivalent to Rust's `mode & 0o077 == 0`.
  static bool isPrivateUnixMode(int mode) => (mode & _groupOrOtherMask) == 0;

  /// Endpoint used before per-user endpoints existed.
  ///
  /// Never connect to it: on Windows the name is shared by every account on the
  /// machine. It only feeds diagnostics and the "restart the old daemon" hint.
  static String legacyEndpoint() => Platform.isWindows
      ? r'\\.\pipe\dwoagent'
      : _join(Directory.systemTemp.path, socketFileName);

  /// Lock file that belongs to [legacyEndpoint].
  static String legacyLockPath() =>
      _join(Directory.systemTemp.path, lockFileName);

  /// Windows directory selection, exposed for tests and diagnostics.
  ///
  /// Matches Rust: the known folder wins, otherwise the per-user temp directory
  /// with the identity key appended. Without either there is no safe answer, so
  /// this throws instead of producing a shared `DwoAgent-unknown` directory.
  static String resolveWindowsRuntimeDir({
    String? localAppData,
    String? systemTemp,
    String? userKey,
  }) {
    if (localAppData != null) {
      return _join(
          _join(localAppData, _windowsDataDirectory), _windowsRunDirectory);
    }
    if (userKey == null) {
      throw StateError(
          'Cannot read the current process token user SID; no per-user runtime directory can be derived');
    }
    return _join(
        _join(systemTemp ?? Directory.systemTemp.path,
            '$_windowsDataDirectory-$userKey'),
        _windowsRunDirectory);
  }

  /// Unix directory selection, exposed for tests and diagnostics.
  ///
  /// A base directory is only used when it is a real (non-symlink) directory,
  /// group/other have no access at all, and its owner is this uid; everything
  /// else falls back to the uid-suffixed temp directory, exactly like the
  /// daemon. Other Unix targets do not probe `XDG_RUNTIME_DIR`, because the
  /// daemon does not either.
  static String resolveUnixRuntimeDir({
    required int uid,
    String? xdgRuntimeDir,
    String? userTemp,
    String? systemTemp,
  }) {
    if (Platform.isMacOS) {
      if (userTemp != null && _isPrivateDirectory(userTemp, uid)) {
        return _join(userTemp, appDirectory);
      }
      return _join(systemTemp ?? Directory.systemTemp.path, 'dwoagent-$uid');
    }
    if (Platform.isLinux) {
      if (xdgRuntimeDir != null && _isPrivateDirectory(xdgRuntimeDir, uid)) {
        return _join(xdgRuntimeDir, appDirectory);
      }
      return _join('/tmp', 'dwoagent-$uid');
    }
    return _join(systemTemp ?? Directory.systemTemp.path, 'dwoagent-$uid');
  }

  static String? _windowsUserKey() {
    final sid = _EpWin32.tokenSid;
    return sid == null ? null : _fnv1a64Hex(sid);
  }

  static String _windowsUserKeyOrThrow() {
    final key = _windowsUserKey();
    if (key == null) {
      throw StateError(
          'Cannot read the current process token user SID; refusing to use a shared pipe name');
    }
    return key;
  }
}

/// FNV-1a 64 of the identity string, printed as 16 lowercase hex digits.
///
/// The daemon hashes the SID's bytes with the same algorithm; SID strings are
/// ASCII, so hashing UTF-16 code units here produces the same bytes.
String _fnv1a64Hex(String text) {
  final mask = (BigInt.one << 64) - BigInt.one;
  var hash = BigInt.parse('cbf29ce484222325', radix: 16);
  final prime = BigInt.parse('100000001b3', radix: 16);
  for (final unit in text.codeUnits) {
    hash = ((hash ^ BigInt.from(unit)) * prime) & mask;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

String _join(String directory, String name) {
  final separator = Platform.pathSeparator;
  var base = directory;
  while (base.length > 1 && base.endsWith(separator)) {
    base = base.substring(0, base.length - 1);
  }
  return '$base$separator$name';
}

/// Peer uid of a connected Unix socket, or `null` when the kernel does not
/// report it through `getsockopt`.
///
/// Linux uses `SO_PEERCRED` (`struct ucred`), macOS `LOCAL_PEERCRED`
/// (`struct xucred`); both carry the uid in the second 32-bit word. A failure
/// means "cannot verify here"; on Linux and macOS the caller treats that as a
/// refusal instead of trusting the directory.
int? _unixPeerUid(Socket socket) {
  try {
    final option = Platform.isMacOS
        ? RawSocketOption(
            0 /* SOL_LOCAL */, 0x001 /* LOCAL_PEERCRED */, Uint8List(80))
        : RawSocketOption(
            1 /* SOL_SOCKET */, 17 /* SO_PEERCRED */, Uint8List(12));
    final value = socket.getRawOption(option);
    if (value.lengthInBytes < 8) return null;
    final data = ByteData.sublistView(value);
    // `struct xucred` starts with `cr_version`, which must be XUCRED_VERSION
    // (0); anything else means the layout cannot be trusted.
    if (Platform.isMacOS && data.getUint32(0, Endian.host) != 0) return null;
    // `struct ucred { pid, uid, gid }` and `struct xucred { version, uid, … }`
    // both carry the uid in the second 32-bit word.
    return data.getUint32(4, Endian.host);
  } on Object {
    return null;
  }
}

/// Permission bits of an existing path, or `null` when it is missing, a
/// symlink, or unreadable.
int? _permissions(String path) {
  try {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound ||
        type == FileSystemEntityType.link) {
      return null;
    }
    return FileStat.statSync(path).mode & 0x1FF;
  } on FileSystemException {
    return null;
  }
}

/// A base directory is only trusted when it belongs to [uid] and group/other
/// have no access. Symlinks are rejected outright: a link would let another
/// process redirect the daemon into a directory it controls.
bool _isPrivateDirectory(String path, int uid) {
  if (!path.startsWith('/')) return false;
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return false;
  }
  final mode = _permissions(path);
  if (mode == null || !DwoEndpoint.isPrivateUnixMode(mode)) return false;
  final owner = _EpPosix.ownerUid(path);
  if (owner != null) return owner == uid;
  // No exact, layout-independent owner query on this system: a 0700 directory
  // this process can create a file in can only belong to it. Root bypasses
  // permission checks, so it is never accepted without an exact answer.
  return uid != 0 && _canCreateIn(path);
}

/// Ownership probe for systems without `statx`/`getattrlist`.
bool _canCreateIn(String directory) {
  final probe = '$directory${Platform.pathSeparator}'
      '.dwo-owner-$pid-${DateTime.now().microsecondsSinceEpoch}';
  final file = File(probe);
  try {
    file.createSync(exclusive: true);
    return true;
  } on FileSystemException {
    return false;
  } finally {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Best effort: the probe is only an ownership hint.
    }
  }
}

/// Lazily bound Win32 entry points. Nothing here is touched on Unix: the
/// library is loaded on first access, and only the Windows path selects it.
final class _EpWin32 {
  static final DynamicLibrary _advapi = DynamicLibrary.open('advapi32.dll');
  static final DynamicLibrary _kernel = DynamicLibrary.open('kernel32.dll');
  static final DynamicLibrary _shell = DynamicLibrary.open('shell32.dll');
  static final DynamicLibrary _ole = DynamicLibrary.open('ole32.dll');

  static const int _tokenQuery = 0x0008;
  static const int _tokenUser = 1;
  static const List<int> _localAppDataTail = [
    0x9D, 0x55, 0x7B, 0x8E, 0x7F, 0x15, 0x70, 0x91,
  ];

  static final int Function() _getCurrentProcess = _kernel.lookupFunction<
      IntPtr Function(), int Function()>('GetCurrentProcess');
  static final int Function(int, int, Pointer<IntPtr>) _openProcessToken =
      _advapi.lookupFunction<Int32 Function(IntPtr, Uint32, Pointer<IntPtr>),
          int Function(int, int, Pointer<IntPtr>)>('OpenProcessToken');
  static final int Function(int, int, Pointer<Void>, int,
          Pointer<Uint32>) _getTokenInformation =
      _advapi.lookupFunction<
          Int32 Function(
              IntPtr, Int32, Pointer<Void>, Uint32, Pointer<Uint32>),
          int Function(int, int, Pointer<Void>, int,
              Pointer<Uint32>)>('GetTokenInformation');
  static final int Function(Pointer<Void>, Pointer<Pointer<Utf16>>)
      _convertSidToStringSid = _advapi.lookupFunction<
          Int32 Function(Pointer<Void>, Pointer<Pointer<Utf16>>),
          int Function(
              Pointer<Void>, Pointer<Pointer<Utf16>>)>('ConvertSidToStringSidW');
  static final int Function(int) _closeHandle =
      _kernel.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
          'CloseHandle');
  static final int Function(int) _localFree =
      _kernel.lookupFunction<IntPtr Function(IntPtr), int Function(int)>(
          'LocalFree');
  static final int Function(
          Pointer<_EpGuid>, int, int, Pointer<Pointer<Utf16>>)
      _shGetKnownFolderPath = _shell.lookupFunction<
          Int32 Function(Pointer<_EpGuid>, Uint32, IntPtr,
              Pointer<Pointer<Utf16>>),
          int Function(Pointer<_EpGuid>, int, int,
              Pointer<Pointer<Utf16>>)>('SHGetKnownFolderPath');
  static final void Function(Pointer<Void>) _coTaskMemFree =
      _ole.lookupFunction<Void Function(Pointer<Void>),
          void Function(Pointer<Void>)>('CoTaskMemFree');

  /// The user SID behind the current process token, or `null` when it cannot be
  /// read (the endpoint then fails closed instead of using a shared name).
  static String? get tokenSid {
    final token = calloc<IntPtr>();
    final needed = calloc<Uint32>();
    try {
      if (_openProcessToken(_getCurrentProcess(), _tokenQuery, token) == 0) {
        return null;
      }
      try {
        _getTokenInformation(token.value, _tokenUser, nullptr, 0, needed);
        if (needed.value == 0) return null;
        final buffer = calloc<Uint8>(needed.value);
        try {
          if (_getTokenInformation(token.value, _tokenUser, buffer.cast<Void>(),
                  needed.value, needed) ==
              0) {
            return null;
          }
          // `TOKEN_USER` starts with the SID pointer on every architecture.
          final sid = Pointer<Void>.fromAddress(buffer.cast<IntPtr>().value);
          final text = calloc<Pointer<Utf16>>();
          try {
            if (_convertSidToStringSid(sid, text) == 0) return null;
            try {
              return text.value.toDartString();
            } finally {
              _localFree(text.value.address);
            }
          } finally {
            calloc.free(text);
          }
        } finally {
          calloc.free(buffer);
        }
      } finally {
        _closeHandle(token.value);
      }
    } finally {
      calloc.free(token);
      calloc.free(needed);
    }
  }

  /// `%LOCALAPPDATA%` as the shell defines it, not as the environment claims.
  static String? get localAppData {
    final guid = calloc<_EpGuid>();
    final path = calloc<Pointer<Utf16>>();
    try {
      guid.ref
        ..data1 = 0xF1B32785
        ..data2 = 0x6FBA
        ..data3 = 0x4FCF;
      for (var index = 0; index < _localAppDataTail.length; index++) {
        guid.ref.data4[index] = _localAppDataTail[index];
      }
      final result = _shGetKnownFolderPath(guid, 0, 0, path);
      if (result < 0 || path.value.address == 0) return null;
      try {
        return path.value.toDartString();
      } finally {
        _coTaskMemFree(path.value.cast<Void>());
      }
    } finally {
      calloc.free(guid);
      calloc.free(path);
    }
  }
}

final class _EpGuid extends Struct {
  @Uint32()
  external int data1;
  @Uint16()
  external int data2;
  @Uint16()
  external int data3;
  @Array(8)
  external Array<Uint8> data4;
}

/// Lazily bound POSIX calls; only reached when [Platform.isWindows] is false.
final class _EpPosix {
  static final DynamicLibrary _libc = DynamicLibrary.process();

  /// `_CS_DARWIN_USER_TEMP_DIR` from `<unistd.h>`.
  static const int _darwinUserTempDir = 65537;

  /// `<fcntl.h>`: `AT_FDCWD`, `AT_SYMLINK_NOFOLLOW`; `<linux/stat.h>`:
  /// `STATX_MODE`, `STATX_UID`.
  static const int _atFdcwd = -100;
  static const int _atSymlinkNofollow = 0x100;
  static const int _statxMode = 0x2;
  static const int _statxUid = 0x8;

  /// `struct statx` is part of the Linux UAPI - identical on every
  /// architecture, unlike `struct stat`. `stx_uid` sits at byte 20 (after
  /// `stx_mask` 0, `stx_blksize` 4, `stx_attributes` 8, `stx_nlink` 16) and
  /// `stx_mode` at byte 28; `stx_mask` says which of them are filled in.
  static const int _statxBufferSize = 256;
  static const int _statxUidOffset = 20;
  static const int _statxModeOffset = 28;

  /// `<sys/attr.h>`: `ATTR_BIT_MAP_COUNT`, `ATTR_CMN_OWNERID` (0x8000, not the
  /// neighbouring `ATTR_CMN_FSID`), `FSOPT_NOFOLLOW`.
  static const int _attrBitMapCount = 5;
  static const int _attrCommonOwnerId = 0x8000;
  static const int _fsOptionNoFollow = 0x1;

  static final int uid =
      _libc.lookupFunction<Uint32 Function(), int Function()>('getuid',
          isLeaf: true)();
  static final int Function(int, Pointer<Uint8>, int) _confstr =
      _libc.lookupFunction<IntPtr Function(Int32, Pointer<Uint8>, IntPtr),
          int Function(int, Pointer<Uint8>, int)>('confstr');

  /// `statx(2)` only exists on Linux kernels 4.11+ / glibc 2.28+.
  static final int Function(int, Pointer<Utf8>, int, int, Pointer<Uint8>)?
      _statx = _lookupStatx();
  static final int Function(Pointer<Utf8>, Pointer<_EpAttrList>, Pointer<Uint8>,
      int, int)? _getattrlist = _lookupGetattrlist();

  /// The kernel-provided per-user temp directory (already 0700), which does not
  /// depend on a `$TMPDIR` a parent process could rewrite.
  static String? darwinUserTemp() {
    final required = _confstr(_darwinUserTempDir, nullptr, 0);
    if (required <= 1) return null;
    final buffer = calloc<Uint8>(required);
    try {
      final written = _confstr(_darwinUserTempDir, buffer, required);
      if (written == 0 || written > required) return null;
      final bytes = buffer.asTypedList(written);
      final end = bytes.indexOf(0);
      return utf8.decode(bytes.sublist(0, end < 0 ? written : end));
    } finally {
      calloc.free(buffer);
    }
  }

  /// Exact owner uid of [path], or `null` when this platform has no
  /// layout-independent query available.
  static int? ownerUid(String path) {
    if (Platform.isLinux) return _statxOwnerUid(path);
    if (Platform.isMacOS) return _getattrlistOwnerUid(path);
    return null;
  }

  static int? _statxOwnerUid(String path) {
    final statx = _statx;
    if (statx == null) return null;
    final expectedMode = _permissions(path);
    if (expectedMode == null) return null;
    final buffer = calloc<Uint8>(_statxBufferSize);
    final text = path.toNativeUtf8();
    try {
      final result = statx(
          _atFdcwd, text, _atSymlinkNofollow, _statxMode | _statxUid, buffer);
      if (result != 0) return null;
      final mask = buffer.cast<Uint32>().value;
      if ((mask & (_statxMode | _statxUid)) != (_statxMode | _statxUid)) {
        return null;
      }
      // Cross-check the mode we read through the buffer with the one Dart's
      // `FileStat` reports: a wrong offset (or a reordered struct) shows up
      // here instead of turning into a bogus owner, and the caller then falls
      // back to the write probe.
      final reportedMode =
          (buffer + _statxModeOffset).cast<Uint16>().value & 0x1FF;
      if (reportedMode != expectedMode) return null;
      return (buffer + _statxUidOffset).cast<Uint32>().value;
    } finally {
      calloc.free(buffer);
      calloc.free(text);
    }
  }

  static int? _getattrlistOwnerUid(String path) {
    final getattrlist = _getattrlist;
    if (getattrlist == null) return null;
    final attributes = calloc<_EpAttrList>();
    final buffer = calloc<Uint8>(16);
    final text = path.toNativeUtf8();
    try {
      attributes.ref
        ..bitmapCount = _attrBitMapCount
        ..reserved = 0
        ..commonAttr = _attrCommonOwnerId
        ..volumeAttr = 0
        ..directoryAttr = 0
        ..fileAttr = 0
        ..forkAttr = 0;
      if (getattrlist(text, attributes, buffer, 16, _fsOptionNoFollow) != 0) {
        return null;
      }
      // `u_int32_t length`, then the only requested attribute
      // (`ATTR_CMN_OWNERID`, a `uid_t`).
      final length = buffer.cast<Uint32>().value;
      if (length != 8) return null;
      return (buffer + 4).cast<Uint32>().value;
    } finally {
      calloc.free(buffer);
      calloc.free(attributes);
      calloc.free(text);
    }
  }

  static int Function(int, Pointer<Utf8>, int, int, Pointer<Uint8>)?
      _lookupStatx() {
    try {
      return _libc.lookupFunction<
          Int32 Function(Int32, Pointer<Utf8>, Int32, Uint32, Pointer<Uint8>),
          int Function(int, Pointer<Utf8>, int, int,
              Pointer<Uint8>)>('statx');
    } on ArgumentError {
      return null;
    }
  }

  static int Function(
          Pointer<Utf8>, Pointer<_EpAttrList>, Pointer<Uint8>, int, int)?
      _lookupGetattrlist() {
    try {
      return _libc.lookupFunction<
          Int32 Function(Pointer<Utf8>, Pointer<_EpAttrList>, Pointer<Uint8>,
              IntPtr, IntPtr),
          int Function(Pointer<Utf8>, Pointer<_EpAttrList>, Pointer<Uint8>, int,
              int)>('getattrlist');
    } on ArgumentError {
      return null;
    }
  }
}

/// `struct attrlist` from `<sys/attr.h>`.
final class _EpAttrList extends Struct {
  @Uint16()
  external int bitmapCount;
  @Uint16()
  external int reserved;
  @Uint32()
  external int commonAttr;
  @Uint32()
  external int volumeAttr;
  @Uint32()
  external int directoryAttr;
  @Uint32()
  external int fileAttr;
  @Uint32()
  external int forkAttr;
}
