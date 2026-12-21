import 'dart:io';

import 'package:http/io_client.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_store/weft_store.dart';

import 'on_device/on_device_client.dart';

/// Where the app binds `weft_ai`'s ports to its own pieces: the one place an
/// HTTP client for AI is made.

/// The [LlmClient] an AI request makes for itself when none is given.
///
/// Requests to [kOnDeviceLlmBaseUrl] never reach the network: its HTTP client
/// answers them from the model on the phone (see [OnDeviceLlmClient]).
/// Whoever calls this owns the client and closes it.
LlmClient openLlmClient() => HttpLlmClient(
  OnDeviceLlmClient(
    IOClient(HttpClient()..connectionTimeout = kLlmConnectTimeout),
  ),
);

/// The settings store as the prompt store's [AiPromptSettings].
extension SettingsStoreAiPrompts on SettingsStore {
  AiPromptSettings get aiPrompts => _SettingsStorePrompts(this);
}

class _SettingsStorePrompts implements AiPromptSettings {
  const _SettingsStorePrompts(this._settings);

  final SettingsStore _settings;

  @override
  String? getString(String key) => _settings.getString(key);

  @override
  void setString(String key, String value) => _settings.setString(key, value);

  @override
  void remove(String key) => _settings.remove(key);
}
