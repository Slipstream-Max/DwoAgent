import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

final class _Overlapped extends Struct {
  @UintPtr()
  external int internal;
  @UintPtr()
  external int internalHigh;
  @Uint32()
  external int offset;
  @Uint32()
  external int offsetHigh;
  @IntPtr()
  external int event;
}

typedef _Completion = Void Function(Pointer<Void>, Pointer<Void>,
    Pointer<_Overlapped>, Uint32, UintPtr, Pointer<Void>);

final _kernel = DynamicLibrary.open('kernel32.dll');
final _advapi = DynamicLibrary.open('advapi32.dll');
final _open = _kernel.lookupFunction<
    IntPtr Function(
        Pointer<Utf16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr),
    int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int,
        int)>('CreateFileW', isLeaf: true);
final _lastError = _kernel.lookupFunction<Uint32 Function(), int Function()>(
    'GetLastError',
    isLeaf: true);
final _closeHandle = _kernel
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final _createIo = _kernel.lookupFunction<
    Pointer<Void> Function(IntPtr, Pointer<NativeFunction<_Completion>>,
        Pointer<Void>, Pointer<Void>),
    Pointer<Void> Function(int, Pointer<NativeFunction<_Completion>>,
        Pointer<Void>, Pointer<Void>)>('CreateThreadpoolIo');
final _startIo = _kernel.lookupFunction<Void Function(Pointer<Void>),
    void Function(Pointer<Void>)>('StartThreadpoolIo');
final _cancelStart = _kernel.lookupFunction<Void Function(Pointer<Void>),
    void Function(Pointer<Void>)>('CancelThreadpoolIo');
final _waitForIoCallbacks = _kernel.lookupFunction<
    Void Function(Pointer<Void>, Int32),
    void Function(Pointer<Void>, int)>('WaitForThreadpoolIoCallbacks');
final _closeIo = _kernel.lookupFunction<Void Function(Pointer<Void>),
    void Function(Pointer<Void>)>('CloseThreadpoolIo');
final _cancelIo = _kernel.lookupFunction<
    Int32 Function(IntPtr, Pointer<_Overlapped>),
    int Function(int, Pointer<_Overlapped>)>('CancelIoEx');
final _read = _kernel.lookupFunction<
    Int32 Function(
        IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<_Overlapped>),
    int Function(int, Pointer<Uint8>, int, Pointer<Uint32>,
        Pointer<_Overlapped>)>('ReadFile', isLeaf: true);
final _write = _kernel.lookupFunction<
    Int32 Function(
        IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<_Overlapped>),
    int Function(int, Pointer<Uint8>, int, Pointer<Uint32>,
        Pointer<_Overlapped>)>('WriteFile', isLeaf: true);
final _getSecurityInfo = _advapi.lookupFunction<
    Uint32 Function(
        IntPtr,
        Int32,
        Uint32,
        Pointer<Pointer<Void>>,
        Pointer<Pointer<Void>>,
        Pointer<Pointer<Void>>,
        Pointer<Pointer<Void>>,
        Pointer<Pointer<Void>>),
    int Function(
        int,
        int,
        int,
        Pointer<Pointer<Void>>,
        Pointer<Pointer<Void>>,
        Pointer<Pointer<Void>>,
        Pointer<Pointer<Void>>,
        Pointer<Pointer<Void>>)>('GetSecurityInfo');
final _convertSidToString = _advapi.lookupFunction<
    Int32 Function(Pointer<Void>, Pointer<Pointer<Utf16>>),
    int Function(
        Pointer<Void>, Pointer<Pointer<Utf16>>)>('ConvertSidToStringSidW');
final _freeLocal = _kernel
    .lookupFunction<IntPtr Function(IntPtr), int Function(int)>('LocalFree');

class _Operation {
  _Operation(this.reading, this.length) : buffer = calloc<Uint8>(length);
  final bool reading;
  final int length;
  final Pointer<Uint8> buffer;
  final overlapped = calloc<_Overlapped>();
  final done = Completer<void>();
  void free() {
    calloc.free(buffer);
    calloc.free(overlapped);
  }
}

/// Overlapped Windows named-pipe I/O. OS threadpool completions are posted to
/// Dart; no blocking reader isolate, helper process, polling timer or UI wait.
class WindowsPipe {
  WindowsPipe._(this._handle) {
    _callback = NativeCallable<_Completion>.listener(_completed);
    _io = _createIo(_handle, _callback.nativeFunction, nullptr, nullptr);
    if (_io == nullptr) {
      final error = _lastError();
      _callback.close();
      _closeHandle(_handle);
      throw OSError('CreateThreadpoolIo failed', error);
    }
    _readNext();
  }

  final int _handle;
  late final NativeCallable<_Completion> _callback;
  late final Pointer<Void> _io;
  final _incoming = StreamController<List<int>>();
  final _operations = <int, _Operation>{};
  final _released = Completer<void>();
  Future<void> _writeTail = Future.value();
  bool _closed = false;

  Stream<List<int>> get bytes => _incoming.stream;

  /// Owner SID of the pipe server, read from the connected handle.
  ///
  /// The pipe name is a predictable per-user digest, so another account can
  /// create it first. Callers must refuse a pipe whose owner is not the
  /// current user; `null` means the owner could not be read, which is also a
  /// refusal.
  String? serverOwnerSid() {
    const seKernelObject = 6;
    const ownerSecurityInformation = 0x1;
    final owner = calloc<Pointer<Void>>();
    final descriptor = calloc<Pointer<Void>>();
    try {
      final status = _getSecurityInfo(
        _handle,
        seKernelObject,
        ownerSecurityInformation,
        owner,
        nullptr,
        nullptr,
        nullptr,
        descriptor,
      );
      if (status != 0 || owner.value.address == 0) return null;
      final text = calloc<Pointer<Utf16>>();
      try {
        if (_convertSidToString(owner.value, text) == 0) return null;
        try {
          return text.value.toDartString();
        } finally {
          _freeLocal(text.value.address);
        }
      } finally {
        calloc.free(text);
      }
    } finally {
      // `owner` points into the descriptor, so free exactly once, here.
      final descriptorAddress = descriptor.value.address;
      if (descriptorAddress != 0) _freeLocal(descriptorAddress);
      calloc.free(owner);
      calloc.free(descriptor);
    }
  }

  static Future<WindowsPipe> connect(String endpoint, Duration timeout) async {
    if (!endpoint.startsWith(r'\\.\pipe\') || timeout <= Duration.zero) {
      throw ArgumentError('Expected a local named pipe and positive timeout');
    }
    _lastError(); // Resolve the lazy FFI binding before an OS call sets last-error.
    final path = endpoint.toNativeUtf16();
    final elapsed = Stopwatch()..start();
    try {
      while (true) {
        // OPEN_EXISTING | FILE_FLAG_OVERLAPPED, read/write, no inherited handle.
        final handle = _open(path, 0xc0000000, 0, nullptr, 3, 0x40000000, 0);
        if (handle != -1) return WindowsPipe._(handle);
        final error = _lastError();
        if (error != 231 || elapsed.elapsed >= timeout) {
          throw OSError('Cannot connect to local daemon', error);
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    } finally {
      calloc.free(path);
    }
  }

  Future<void> send(List<int> bytes) {
    final result = _writeTail.then((_) async {
      if (_closed) throw StateError('IPC connection is closed');
      if (bytes.isEmpty) return;
      final operation = _Operation(false, bytes.length);
      operation.buffer.asTypedList(bytes.length).setAll(0, bytes);
      _issue(operation);
      await operation.done.future;
    });
    _writeTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  void _readNext() {
    if (!_closed) _issue(_Operation(true, 64 * 1024));
  }

  void _issue(_Operation operation) {
    _operations[operation.overlapped.address] = operation;
    _startIo(_io);
    final success = operation.reading
        ? _read(_handle, operation.buffer, operation.length, nullptr,
            operation.overlapped)
        : _write(_handle, operation.buffer, operation.length, nullptr,
            operation.overlapped);
    if (success == 0) {
      final error = _lastError();
      if (error != 997) {
        // Immediate failure has no completion callback. Balance StartThreadpoolIo.
        _cancelStart(_io);
        _finish(operation.overlapped, error, 0);
      }
    }
  }

  void _completed(
      Pointer<Void> instance,
      Pointer<Void> context,
      Pointer<_Overlapped> overlapped,
      int error,
      int transferred,
      Pointer<Void> io) {
    _finish(overlapped, error, transferred);
  }

  void _finish(Pointer<_Overlapped> overlapped, int error, int transferred) {
    final operation = _operations.remove(overlapped.address);
    if (operation == null) return;
    final failure = error == 0 ? null : OSError('IPC I/O failed', error);
    if (operation.reading) {
      if (!_closed && failure == null && transferred > 0) {
        _incoming
            .add(Uint8List.fromList(operation.buffer.asTypedList(transferred)));
      }
    } else {
      if (failure != null || transferred != operation.length) {
        operation.done
            .completeError(failure ?? StateError('Incomplete IPC write'));
      } else {
        operation.done.complete();
      }
    }
    operation.free();
    if (!_closed &&
        (failure != null || (operation.reading && transferred == 0))) {
      if (failure != null && error != 109) _incoming.addError(failure);
      unawaited(close());
    } else if (!_closed && operation.reading) {
      _readNext();
    }
    _releaseIfReady();
  }

  Future<void> close() {
    if (!_closed) {
      _closed = true;
      _cancelIo(_handle, nullptr);
      unawaited(_incoming.close());
      _releaseIfReady();
    }
    return _released.future;
  }

  void _releaseIfReady() {
    // Buffers/callback stay alive until every cancelled native I/O reports back.
    if (!_closed || _operations.isNotEmpty || _released.isCompleted) return;
    // The listener posts completion to Dart before its native trampoline
    // returns. All results have been delivered, so now wait for the native
    // callbacks to return without cancelling them or waiting on the isolate.
    _waitForIoCallbacks(_io, 0);
    _closeIo(_io);
    _closeHandle(_handle);
    _callback.close();
    _released.complete();
  }
}
