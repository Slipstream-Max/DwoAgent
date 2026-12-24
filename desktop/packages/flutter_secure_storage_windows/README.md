This is the unchanged Dart implementation and BSD license from
`flutter_secure_storage_windows` 4.2.2 (https://pub.dev/packages/flutter_secure_storage_windows).
Only its plugin registration is changed: `dartPluginClass` is registered and
the legacy C++ `pluginClass` is omitted, so Windows ARM64 builds do not need ATL.

The default backend uses per-user Windows DPAPI via FFI. Keep
`WindowsOptions(useBackwardCompatibility: false)`, which is the upstream default.
The legacy native MethodChannel backend is unavailable in this package.
Our previous application stored tokens in its own JSON file; `SecureSecretStore`
migrates those tokens into the default DPAPI backend.

When upgrading upstream, review this registration change and the dependency
override together. No encryption algorithm is implemented or modified here.
