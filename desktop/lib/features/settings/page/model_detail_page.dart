import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/settings_models.dart';
import '../model/settings_wire.dart';
import '../widget/catalog_visuals.dart';
import '../widget/settings_model_picker.dart';

/// Stable card identity keeps an unfinished name from replacing another model.
class ModelEditDraft {
  ModelEditDraft(
    ModelEntry model, {
    required bool family,
    Map<String, Object?> raw = const {},
    this.isNew = false,
    this.baseModel,
  }) : name = family ? model.requestId : model.label,
       originalId = model.requestId,
       contextSummary = model.contextShort.isEmpty
           ? model.context
           : model.contextShort,
       value = _buildInitialValue(
         model,
         family: family,
         raw: raw,
         isNew: isNew,
       );

  static Map<String, Object?> _buildInitialValue(
    ModelEntry model, {
    required bool family,
    required Map<String, Object?> raw,
    required bool isNew,
  }) {
    final result = <String, Object?>{
      for (final entry in raw.entries)
        if (family || entry.value != null) entry.key: entry.value,
    };
    if (family) {
      result.remove('hostedTools');
      result.remove('promptCacheKey');
      result.remove('imageFileUrl');
      result.remove('reasoningEfforts');
      result.remove('defaultReasoningEffort');
      result.remove('reasoningSummary');
    }
    if (family && (isNew || raw.isEmpty)) {
      result['modelName'] = raw['modelName'] ?? model.label;
      result['contextWindowTokens'] =
          raw['contextWindowTokens'] ??
          int.tryParse(model.context.split(' ').first) ??
          0;
      result['maxOutputTokens'] =
          raw['maxOutputTokens'] ??
          int.tryParse(model.maxOutput.split(' ').first) ??
          0;
      final caps = <String, Object?>{
        if (model.image) 'image': true,
        if (model.audio) 'audio': true,
        if (model.video) 'video': true,
      };
      if (caps.isNotEmpty) {
        result['capabilities'] = caps;
      } else {
        result.remove('capabilities');
      }
      final reasoning = <String, Object?>{
        if (model.efforts.isNotEmpty) 'efforts': [...model.efforts],
        if (model.efforts.isNotEmpty) 'default': model.defaultEffort,
        if (model.reasoningSummary != null &&
            model.reasoningSummary!.isNotEmpty)
          'summary': model.reasoningSummary,
      };
      if (reasoning.isNotEmpty) {
        result['reasoning'] = reasoning;
      } else {
        result.remove('reasoning');
      }
    } else if (!family) {
      result['modelId'] = raw['modelId'] ?? model.requestId;
      result['profile'] = raw['profile'] ?? model.profile;
    }
    return result;
  }

  String name;
  final String originalId;
  ModelEntry? baseModel;
  final String contextSummary;
  final bool isNew;
  final Map<String, Object?> value;

  String get summary {
    final context = value['contextWindowTokens'];
    final output = value['maxOutputTokens'];
    if (context == null && output == null) return contextSummary;
    return [
      if (context != null)
        DwoL10n.current.isEnglish ? '$context context' : '$context 上下文',
      if (output != null)
        DwoL10n.current.isEnglish ? '$output output' : '$output 输出',
    ].join(' · ');
  }
}

enum _CapabilityDrawer { vision, thinking, tools }

/// Compact inline model editor with 2/3-column grids and expandable capability
/// drawers (vision, thinking, hosted tools) plus cache key and sampling fields.
class ModelEditorFields extends StatefulWidget {
  const ModelEditorFields({
    super.key,
    required this.draft,
    required this.family,
    required this.onChanged,
    this.hostedToolOptions = const [],
    this.providerHostedTools = const [],
    this.providerImageFileUrl,
    this.providerPromptCacheKey,
    this.families = const [],
    this.templateCandidates = const [],
    this.onSelectTemplate,
    this.onDetachTemplate,
    this.isFallbackTemplate = false,
    this.defaultImageFileUrl = '',
    this.readOnly = false,
  });

  final ModelEditDraft draft;
  final bool family;
  final VoidCallback onChanged;
  final List<String> hostedToolOptions;
  final List<String> providerHostedTools;
  final String? providerImageFileUrl;
  final String? providerPromptCacheKey;
  final List<ModelFamilyEntry> families;
  final List<Map<String, Object?>> templateCandidates;
  final ValueChanged<String>? onSelectTemplate;
  final VoidCallback? onDetachTemplate;
  final bool isFallbackTemplate;
  final String defaultImageFileUrl;
  final bool readOnly;

  @override
  State<ModelEditorFields> createState() => _ModelEditorFieldsState();
}

class _ModelEditorFieldsState extends State<ModelEditorFields> {
  final _toolInput = TextEditingController();
  final _customCacheInput = TextEditingController();
  _CapabilityDrawer? _openDrawer;
  bool _samplingExpanded = false;
  bool _customCacheMode = false;
  String? _cacheError;
  String? _toolError;

  ModelEditDraft get draft => widget.draft;
  bool get family => widget.family;
  bool get readOnly => widget.readOnly;
  VoidCallback get onChanged => widget.onChanged;

  ModelEntry? get _base {
    if (family) return null;
    final profile = draft.value['profile'];
    for (final entry in widget.families) {
      for (final model in entry.models) {
        if ('${entry.label}/${model.requestId}' == profile) return model;
      }
    }
    final fallback = draft.baseModel;
    if (fallback != null && fallback.profile == profile) return fallback;
    return null;
  }

  bool get _isBoundProvider => !family && _base != null;
  bool get _toolsReadOnly => readOnly && !family;

  List<String> get _hostedTools => draft.value.containsKey('hostedTools')
      ? (draft.value['hostedTools'] as List? ?? const [])
            .whereType<String>()
            .toList()
      : widget.providerHostedTools;

  List<String> get _hostedToolOptions => {
    ...widget.hostedToolOptions,
    ...widget.providerHostedTools,
    ..._hostedTools,
  }.toList();

  ({bool image, bool audio, bool video}) get _effectiveCaps {
    if (draft.value.containsKey('capabilities')) {
      return capabilitiesFromWire(draft.value);
    }
    final base = _base;
    if (base != null) {
      return (image: base.image, audio: base.audio, video: base.video);
    }
    return (image: false, audio: false, video: false);
  }

  /// Effective `imageFileUrl` for a provider model (null/empty = inline).
  String? get _effectiveImageFileUrl {
    if (family) return null;
    if (draft.value.containsKey('imageFileUrl')) {
      final raw = draft.value['imageFileUrl']?.toString().trim() ?? '';
      return raw.isEmpty ? null : raw;
    }
    final prov = widget.providerImageFileUrl?.trim() ?? '';
    return prov.isEmpty ? null : prov;
  }

  bool get _hasReasoningOverride =>
      draft.value.containsKey('reasoning') ||
      draft.value.containsKey('reasoningEfforts') ||
      draft.value.containsKey('defaultReasoningEffort') ||
      draft.value.containsKey('reasoningSummary');

  ({List<String> efforts, String defaultEffort, String? summary})
  get _effectiveReasoning {
    if (_hasReasoningOverride) {
      return reasoningFromWire(draft.value);
    }
    final base = _base;
    if (base != null) {
      return (
        efforts: base.efforts,
        defaultEffort: base.defaultEffort,
        summary: base.reasoningSummary,
      );
    }
    return (efforts: const <String>[], defaultEffort: 'auto', summary: null);
  }

  List<String> get _effectiveEfforts => _effectiveReasoning.efforts;

  String get _effectiveDefaultEffort {
    final efforts = _effectiveEfforts;
    final preferred = _effectiveReasoning.defaultEffort;
    if (efforts.isEmpty) return 'auto';
    return efforts.contains(preferred) ? preferred : efforts.first;
  }

  bool get _effectiveReasoningSummary => _effectiveReasoning.summary == 'auto';

  String? get _rawCacheKey => draft.value.containsKey('promptCacheKey')
      ? draft.value['promptCacheKey']?.toString()
      : widget.providerPromptCacheKey;

  String? get _configuredCacheKey {
    final trimmed = _rawCacheKey?.trim();
    return (trimmed == null || trimmed.isEmpty || trimmed == 'off')
        ? null
        : trimmed;
  }

  String get _defaultImageFileUrl {
    final prov = widget.providerImageFileUrl?.trim() ?? '';
    if (prov.isNotEmpty) return prov;
    return widget.defaultImageFileUrl.trim();
  }

  @override
  void initState() {
    super.initState();
    final configured = _configuredCacheKey;
    if (configured != null && configured != 'session') {
      _customCacheMode = true;
      _customCacheInput.text = configured;
    }
  }

  @override
  void didUpdateWidget(covariant ModelEditorFields oldWidget) {
    super.didUpdateWidget(oldWidget);
    final configured = _configuredCacheKey;
    if (configured != null && configured != 'session') {
      _customCacheMode = true;
      if (_customCacheInput.text != configured && _cacheError == null) {
        _customCacheInput.text = configured;
      }
    } else if (oldWidget.draft != widget.draft) {
      _customCacheMode = false;
      _customCacheInput.clear();
      _cacheError = null;
      _toolError = null;
    }
  }

  @override
  void dispose() {
    _toolInput.dispose();
    _customCacheInput.dispose();
    super.dispose();
  }

  void _set(String key, Object? value) {
    draft.value[key] = value;
    onChanged();
  }

  void _optional(String key, String text, {bool integer = false}) {
    if (text.trim().isEmpty) {
      draft.value.remove(key);
      onChanged();
    } else {
      _set(key, (integer ? int.tryParse(text) : double.tryParse(text)) ?? text);
    }
  }

  void _resetKey(String key) {
    draft.value.remove(key);
    FocusManager.instance.primaryFocus?.unfocus();
    onChanged();
  }

  void _writeCapabilities({
    required bool image,
    required bool audio,
    required bool video,
  }) {
    final map = <String, Object?>{
      if (image) 'image': true,
      if (audio) 'audio': true,
      if (video) 'video': true,
    };
    if (family && map.isEmpty) {
      draft.value.remove('capabilities');
    } else {
      draft.value['capabilities'] = map;
    }
    if (!image && !family) {
      draft.value.remove('imageFileUrl');
    }
    onChanged();
  }

  void _toggleModality(String modality) {
    final cur = _effectiveCaps;
    _writeCapabilities(
      image: modality == 'image' ? !cur.image : cur.image,
      audio: modality == 'audio' ? !cur.audio : cur.audio,
      video: modality == 'video' ? !cur.video : cur.video,
    );
  }

  void _setImageTransferMode(String mode) {
    if (mode == 'fileRef') {
      final current = _effectiveImageFileUrl ?? '';
      final url = current.isNotEmpty ? current : _defaultImageFileUrl;
      _set('imageFileUrl', url);
    } else {
      final hasProviderFileRef =
          (widget.providerImageFileUrl?.trim().isNotEmpty ?? false);
      if (hasProviderFileRef) {
        // Explicit empty string overrides provider-level fileRef back to inline.
        _set('imageFileUrl', '');
      } else {
        draft.value.remove('imageFileUrl');
        onChanged();
      }
    }
  }

  void _writeReasoning({
    required List<String> efforts,
    required String defaultEffort,
    required String? summary,
  }) {
    draft.value.remove('reasoningEfforts');
    draft.value.remove('defaultReasoningEffort');
    draft.value.remove('reasoningSummary');
    final map = <String, Object?>{
      if (efforts.isNotEmpty) 'efforts': efforts,
      if (efforts.isNotEmpty) 'default': defaultEffort,
      if (efforts.isNotEmpty && summary != null && summary.isNotEmpty)
        'summary': summary,
    };
    if (family && map.isEmpty) {
      draft.value.remove('reasoning');
    } else {
      draft.value['reasoning'] = map;
    }
    onChanged();
  }

  void _toggleEffort(String effort) {
    final current = [..._effectiveEfforts];
    if (current.contains(effort)) {
      current.remove(effort);
    } else {
      current.add(effort);
      current.sort((a, b) {
        final ia = reasoningOptions.indexOf(a);
        final ib = reasoningOptions.indexOf(b);
        return (ia < 0 ? 99 : ia).compareTo(ib < 0 ? 99 : ib);
      });
    }
    final defaultNow = _effectiveDefaultEffort;
    final nextDefault = current.contains(defaultNow)
        ? defaultNow
        : (current.isEmpty ? 'auto' : current.first);
    _writeReasoning(
      efforts: current,
      defaultEffort: nextDefault,
      summary: _effectiveReasoning.summary,
    );
  }

  void _resetReasoning() {
    draft.value.remove('reasoning');
    draft.value.remove('reasoningEfforts');
    draft.value.remove('defaultReasoningEffort');
    draft.value.remove('reasoningSummary');
    onChanged();
  }

  void _addHostedTool(String raw) {
    final name = raw.trim();
    if (name.isEmpty) return;
    if (_hostedTools.contains(name)) {
      setState(() => _toolError = DwoL10n.current.providerToolExists(name));
      return;
    }
    _toolInput.clear();
    setState(() => _toolError = null);
    _set('hostedTools', [..._hostedTools, name]);
  }

  void _toggleHostedTool(String tool) {
    final next = [..._hostedTools];
    if (next.contains(tool)) {
      next.remove(tool);
    } else {
      next.add(tool);
    }
    setState(() => _toolError = null);
    _set('hostedTools', next);
  }

  void _removeHostedTool(String tool) {
    setState(() => _toolError = null);
    _set('hostedTools', _hostedTools.where((v) => v != tool).toList());
  }

  void _selectCacheSegment(String segment) {
    if (segment == 'off') {
      setState(() {
        _customCacheMode = false;
        _cacheError = null;
      });
      _set('promptCacheKey', 'off');
    } else if (segment == 'session') {
      setState(() {
        _customCacheMode = false;
        _cacheError = null;
      });
      _set('promptCacheKey', 'session');
    } else {
      final existing = _configuredCacheKey;
      setState(() {
        _customCacheMode = true;
        _cacheError = null;
        if (existing != null && existing != 'session') {
          _customCacheInput.text = existing;
        }
      });
    }
  }

  void _submitCustomCacheKey(String raw) {
    final value = raw.trim();
    final l10n = DwoL10n.of(context);
    if (value.isEmpty) {
      setState(() => _cacheError = l10n.t('缓存提示键不能为空'));
      return;
    }
    if (value == 'session') {
      setState(() => _cacheError = l10n.t('session 是保留值，请选择“按会话”'));
      return;
    }
    if (value == 'off') {
      setState(() => _cacheError = l10n.t('off 是保留值，请选择“关闭”'));
      return;
    }
    if (value.runes.length > 64) {
      setState(() => _cacheError = l10n.t('缓存提示键最多 64 个字符'));
      return;
    }
    setState(() => _cacheError = null);
    _set('promptCacheKey', value);
  }

  void _toggleDrawer(_CapabilityDrawer target) {
    setState(() {
      _openDrawer = _openDrawer == target ? null : target;
      _toolError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final base = _base;
    final hasSamplingOverride =
        draft.value.containsKey('temperature') ||
        draft.value.containsKey('topP') ||
        draft.value.containsKey('extraBody');

    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 400;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            _buildIdentityGrid(context, narrow),
            if (!family && widget.onSelectTemplate != null)
              _buildTemplateField(context, dwo, base),
            _buildWindowGrid(context, base, narrow),
            _buildCapabilityStrip(context, dwo, l10n),
            if (_openDrawer != null) _buildDrawer(context, dwo, l10n),
            if (!family) _buildCacheKeyRow(context, dwo, l10n, narrow),
            if (!family)
              _buildSamplingSection(context, dwo, hasSamplingOverride, narrow),
          ],
        );
      },
    );
  }

  Widget _buildIdentityGrid(BuildContext context, bool narrow) {
    final Widget left;
    final Widget right;
    if (!family) {
      left = _FieldCell(
        label: context.tr('展示名称'),
        child: CatalogCompactInput(
          value: draft.name,
          hint: context.tr('例如 my-model'),
          onChanged: (v) {
            draft.name = v;
            onChanged();
          },
        ),
      );
      right = _FieldCell(
        label: context.tr('请求 ID'),
        child: CatalogCompactInput(
          value: draft.value['modelId']?.toString() ?? '',
          mono: true,
          hint: context.tr('例如 my-model-v1'),
          onChanged: (v) => _set('modelId', v),
        ),
      );
    } else if (draft.isNew) {
      left = _FieldCell(
        label: context.tr('展示名称'),
        child: CatalogCompactInput(
          value: draft.value['modelName']?.toString() ?? '',
          hint: draft.name.isEmpty ? context.tr('例如 DeepSeek V4') : draft.name,
          onChanged: (v) => _set('modelName', v),
        ),
      );
      right = _FieldCell(
        label: 'Model ID',
        child: CatalogCompactInput(
          value: draft.name,
          mono: true,
          hint: context.tr('例如 deepseek-v4'),
          onChanged: (v) {
            draft.name = v;
            onChanged();
          },
        ),
      );
    } else {
      left = _FieldCell(
        label: context.tr('展示名称'),
        child: CatalogCompactInput(
          value: draft.value['modelName']?.toString() ?? draft.name,
          hint: draft.name,
          onChanged: readOnly ? null : (v) => _set('modelName', v),
        ),
      );
      right = _FieldCell(
        label: 'Model ID',
        child: CatalogCompactInput(value: draft.originalId, mono: true),
      );
    }
    return _ResponsiveRow(narrow: narrow, children: [left, right]);
  }

  Widget _buildTemplateField(
    BuildContext context,
    dynamic dwo,
    ModelEntry? base,
  ) {
    final profile = draft.value['profile']?.toString().trim() ?? '';
    final primaryText = profile.isEmpty
        ? context.tr('兜底模板 · 点击选择现成模板')
        : (base?.label.trim().isNotEmpty == true
              ? base!.label.trim()
              : profile);
    final secondaryText = profile.isNotEmpty && primaryText != profile
        ? profile
        : '';
    return _FieldCell(
      label: context.tr('预设模板'),
      child: DwoModelPicker(
        key: ValueKey('model-template-picker-${draft.originalId}'),
        model: profile,
        reasoning: '',
        models: widget.templateCandidates,
        modelOnly: true,
        customLabel: widget.onDetachTemplate == null
            ? null
            : context.tr('自定义（不绑定模板）'),
        onCustom: widget.onDetachTemplate == null
            ? null
            : () {
                FocusManager.instance.primaryFocus?.unfocus();
                widget.onDetachTemplate!();
              },
        onChanged: (nextProfile, _) {
          if (nextProfile.trim().isEmpty) return;
          FocusManager.instance.primaryFocus?.unfocus();
          widget.onSelectTemplate?.call(nextProfile.trim());
        },
        triggerBuilder: (toggle) => _TemplatePickerTrigger(
          buttonKey: ValueKey('model-template-btn-${draft.originalId}'),
          primaryText: primaryText,
          secondaryText: secondaryText,
          isUnbound: profile.isEmpty,
          isFallback: widget.isFallbackTemplate,
          enabled: !readOnly,
          onTap: toggle,
        ),
      ),
    );
  }

  Widget _buildWindowGrid(BuildContext context, ModelEntry? base, bool narrow) {
    if (family) {
      return _ResponsiveRow(
        narrow: narrow,
        children: [
          _FieldCell(
            label: context.tr('总上下文'),
            child: CatalogCompactInput(
              value: '${draft.value['contextWindowTokens'] ?? ''}',
              mono: true,
              hint: '128000',
              onChanged: readOnly
                  ? null
                  : (v) => _set('contextWindowTokens', int.tryParse(v) ?? v),
            ),
          ),
          _FieldCell(
            label: context.tr('最大输出'),
            child: CatalogCompactInput(
              value: '${draft.value['maxOutputTokens'] ?? ''}',
              mono: true,
              hint: '32000',
              onChanged: readOnly
                  ? null
                  : (v) => _set('maxOutputTokens', int.tryParse(v) ?? v),
            ),
          ),
        ],
      );
    }

    final baseCtx = parseLeadingTokens(base?.context);
    final baseOut = parseLeadingTokens(base?.maxOutput);
    final bound = base != null;
    return _ResponsiveRow(
      narrow: narrow,
      children: [
        _FieldCell(
          label: context.tr('总上下文'),
          onReset: bound && draft.value.containsKey('contextWindowTokens')
              ? () => _resetKey('contextWindowTokens')
              : null,
          child: CatalogCompactInput(
            value: draft.value['contextWindowTokens']?.toString() ?? '',
            mono: true,
            hint: bound ? (baseCtx?.toString() ?? base.context) : '128000',
            onChanged: (v) => bound
                ? _optional('contextWindowTokens', v, integer: true)
                : _set('contextWindowTokens', int.tryParse(v) ?? v),
          ),
        ),
        _FieldCell(
          label: context.tr('最大输出'),
          onReset: bound && draft.value.containsKey('maxOutputTokens')
              ? () => _resetKey('maxOutputTokens')
              : null,
          child: CatalogCompactInput(
            value: draft.value['maxOutputTokens']?.toString() ?? '',
            mono: true,
            hint: bound ? (baseOut?.toString() ?? base.maxOutput) : '32000',
            onChanged: (v) => bound
                ? _optional('maxOutputTokens', v, integer: true)
                : _set('maxOutputTokens', int.tryParse(v) ?? v),
          ),
        ),
        _FieldCell(
          label: context.tr('压缩阈值'),
          onReset: draft.value.containsKey('compactionTriggerRatio')
              ? () => _resetKey('compactionTriggerRatio')
              : null,
          child: CatalogCompactInput(
            value: draft.value['compactionTriggerRatio']?.toString() ?? '',
            mono: true,
            hint: context.tr('跟随全局'),
            onChanged: (v) => _optional('compactionTriggerRatio', v),
          ),
        ),
      ],
    );
  }

  Widget _buildCapabilityStrip(
    BuildContext context,
    dynamic dwo,
    DwoL10n l10n,
  ) {
    final caps = _effectiveCaps;
    final modalityLabels = <String>[
      if (caps.image) context.tr('图片'),
      if (caps.audio) context.tr('音频'),
      if (caps.video) context.tr('视频'),
    ];
    final multimodalValue = modalityLabels.isEmpty
        ? context.tr('仅文本')
        : modalityLabels.join(' · ');
    final efforts = _effectiveEfforts;
    final thinkValue = efforts.isEmpty
        ? context.tr('关闭')
        : (efforts.length == 1
              ? efforts.first
              : (l10n.isEnglish
                    ? '$_effectiveDefaultEffort · ${efforts.length}'
                    : '$_effectiveDefaultEffort · ${efforts.length}档'));
    final toolCount = _hostedTools.length;
    final toolValue = toolCount == 0
        ? context.tr('无')
        : (l10n.isEnglish ? '$toolCount' : '$toolCount 个');

    final visionOverridden =
        _isBoundProvider &&
        (draft.value.containsKey('capabilities') ||
            draft.value.containsKey('imageFileUrl'));
    final thinkOverridden = _isBoundProvider && _hasReasoningOverride;
    final toolsOverridden = !family && draft.value.containsKey('hostedTools');

    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: _CapabilityPill(
            key: const ValueKey('model-select-图像输入'),
            icon: FLucideIcons.eye,
            label: context.tr('多模态'),
            value: multimodalValue,
            positive: modalityLabels.isNotEmpty,
            open: _openDrawer == _CapabilityDrawer.vision,
            overridden: visionOverridden,
            onTap: () => _toggleDrawer(_CapabilityDrawer.vision),
          ),
        ),
        Expanded(
          child: _CapabilityPill(
            key: const ValueKey('model-select-支持的推理强度'),
            icon: FLucideIcons.sparkles,
            label: context.tr('思考'),
            value: thinkValue,
            positive: efforts.isNotEmpty,
            open: _openDrawer == _CapabilityDrawer.thinking,
            overridden: thinkOverridden,
            onTap: () => _toggleDrawer(_CapabilityDrawer.thinking),
          ),
        ),
        if (!family)
          Expanded(
            child: _CapabilityPill(
              key: const ValueKey('model-select-供应商工具'),
              icon: FLucideIcons.globe,
              label: context.tr('托管工具'),
              value: toolValue,
              positive: toolCount > 0,
              open: _openDrawer == _CapabilityDrawer.tools,
              overridden: toolsOverridden,
              onTap: () => _toggleDrawer(_CapabilityDrawer.tools),
            ),
          ),
      ],
    );
  }

  Widget _buildDrawer(BuildContext context, dynamic dwo, DwoL10n l10n) {
    final isDark = dwo.brightness == Brightness.dark;
    return Container(
      key: ValueKey('capability-drawer-${_openDrawer!.name}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? dwo.rowFill : dwo.glassFill,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: dwo.borderSoft,
          width: DwoMetrics.hairlineOf(context),
        ),
      ),
      child: switch (_openDrawer!) {
        _CapabilityDrawer.vision => _buildVisionDrawer(context, dwo),
        _CapabilityDrawer.thinking => _buildThinkingDrawer(context, dwo),
        _CapabilityDrawer.tools => _buildToolsDrawer(context, dwo),
      },
    );
  }

  Widget _buildVisionDrawer(BuildContext context, dynamic dwo) {
    final caps = _effectiveCaps;
    final fileUrl = _effectiveImageFileUrl ?? '';
    final isFileRef = fileUrl.isNotEmpty;
    final canReset =
        _isBoundProvider &&
        (draft.value.containsKey('capabilities') ||
            draft.value.containsKey('imageFileUrl'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        _drawerHeader(
          context,
          dwo,
          title: context.tr('多模态输入'),
          readOnly: readOnly,
          resetKey: const ValueKey('reset-model-select-图像输入'),
          onReset: canReset
              ? () {
                  draft.value.remove('capabilities');
                  draft.value.remove('imageFileUrl');
                  FocusManager.instance.primaryFocus?.unfocus();
                  onChanged();
                }
              : null,
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _SelectableChip(
              key: const ValueKey('modality-chip-image'),
              label: context.tr('图片'),
              selected: caps.image,
              enabled: !readOnly,
              onTap: () => _toggleModality('image'),
            ),
            _SelectableChip(
              key: const ValueKey('modality-chip-audio'),
              label: context.tr('音频'),
              selected: caps.audio,
              enabled: !readOnly,
              onTap: () => _toggleModality('audio'),
            ),
            _SelectableChip(
              key: const ValueKey('modality-chip-video'),
              label: context.tr('视频'),
              selected: caps.video,
              enabled: !readOnly,
              onTap: () => _toggleModality('video'),
            ),
          ],
        ),
        if (!family && caps.image) ...[
          Row(
            spacing: 8,
            children: [
              Text(
                context.tr('图片传输方式'),
                style: DwoText.shellSectionDialogLabel.copyWith(
                  color: dwo.textSecondary,
                ),
              ),
              const Spacer(),
              CatalogSegmentedBar<String>(
                value: isFileRef ? 'fileRef' : 'inline',
                enabled: !readOnly,
                compact: true,
                height: 30,
                horizontalPadding: 10,
                items: [
                  CatalogSegmentItem(
                    itemKey: const ValueKey('vision-option-inline'),
                    value: 'inline',
                    label: context.tr('内联图片'),
                  ),
                  CatalogSegmentItem(
                    itemKey: const ValueKey('vision-option-fileRef'),
                    value: 'fileRef',
                    label: context.tr('文件引用'),
                  ),
                ],
                onChanged: readOnly ? null : _setImageTransferMode,
              ),
            ],
          ),
          if (isFileRef)
            _FieldCell(
              label: context.tr('文件上传接口 URL'),
              child: CatalogCompactInput(
                inputKey: const ValueKey('vision-file-url-input'),
                value: fileUrl,
                mono: true,
                hint: _defaultImageFileUrl.isNotEmpty
                    ? _defaultImageFileUrl
                    : 'https://api.deepseek.com/files',
                onChanged: readOnly ? null : (v) => _set('imageFileUrl', v),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildThinkingDrawer(BuildContext context, dynamic dwo) {
    final efforts = _effectiveEfforts;
    final defaultEffort = _effectiveDefaultEffort;
    final summaryAuto = _effectiveReasoningSummary;
    final hasAnyOverride = _isBoundProvider && _hasReasoningOverride;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        _drawerHeader(
          context,
          dwo,
          title: context.tr('推理强度'),
          hint: readOnly ? null : context.tr('多选 · 全取消即关闭'),
          readOnly: readOnly,
          resetKey: const ValueKey('reset-model-select-支持的推理强度'),
          onReset: hasAnyOverride ? _resetReasoning : null,
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final effort in reasoningOptions)
              _SelectableChip(
                key: ValueKey('effort-chip-$effort'),
                label: effort,
                selected: efforts.contains(effort),
                enabled: !readOnly,
                onTap: () => _toggleEffort(effort),
              ),
          ],
        ),
        if (efforts.isEmpty)
          Text(
            readOnly
                ? context.tr('该模型未开启思考模式')
                : context.tr('当前已关闭思考模式，点选上方任意档位即可开启'),
            style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
          )
        else
          Wrap(
            spacing: 16,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Text(
                    context.tr('默认档位'),
                    style: DwoText.shellSectionDialogLabel.copyWith(
                      color: dwo.textSecondary,
                    ),
                  ),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final effort in efforts)
                        _SelectableChip(
                          key: ValueKey('default-effort-$effort'),
                          label: effort,
                          selected: effort == defaultEffort,
                          compact: true,
                          enabled: !readOnly,
                          onTap: () => _writeReasoning(
                            efforts: efforts,
                            defaultEffort: effort,
                            summary: _effectiveReasoning.summary,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Text(
                    context.tr('思维链摘要'),
                    style: DwoText.shellSectionDialogLabel.copyWith(
                      color: dwo.textSecondary,
                    ),
                  ),
                  CatalogSegmentedBar<bool>(
                    value: summaryAuto,
                    enabled: !readOnly,
                    compact: true,
                    height: 30,
                    horizontalPadding: 10,
                    items: [
                      CatalogSegmentItem(
                        itemKey: const ValueKey('reasoning-summary-off'),
                        value: false,
                        label: context.tr('未设置'),
                      ),
                      CatalogSegmentItem(
                        itemKey: const ValueKey('reasoning-summary-auto'),
                        value: true,
                        label: context.tr('自动摘要'),
                      ),
                    ],
                    onChanged: readOnly
                        ? null
                        : (auto) => _writeReasoning(
                            efforts: efforts,
                            defaultEffort: defaultEffort,
                            summary: auto ? 'auto' : null,
                          ),
                  ),
                ],
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildToolsDrawer(BuildContext context, dynamic dwo) {
    final options = _hostedToolOptions;
    final active = _hostedTools;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        _drawerHeader(
          context,
          dwo,
          title: context.tr('供应商托管工具'),
          readOnly: _toolsReadOnly,
          resetKey: const ValueKey('reset-model-select-供应商工具'),
          onReset: !family && draft.value.containsKey('hostedTools')
              ? () => _resetKey('hostedTools')
              : null,
          extraAction: !_toolsReadOnly && active.isNotEmpty
              ? GestureDetector(
                  key: const ValueKey('clear-hosted-tools'),
                  onTap: () {
                    setState(() => _toolError = null);
                    _set('hostedTools', const <String>[]);
                  },
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: Text(
                      context.tr('全部清空'),
                      style: DwoText.bodySmall.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                )
              : null,
        ),
        if (options.isEmpty)
          Text(
            context.tr('还没有供应商工具，可在下方添加'),
            style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tool in options)
                _SelectableChip(
                  key: ValueKey('hosted-tool-chip-$tool'),
                  label: tool,
                  selected: active.contains(tool),
                  enabled: !_toolsReadOnly,
                  onTap: () => _toggleHostedTool(tool),
                  removeKey: ValueKey('remove-family-tool-$tool'),
                  onRemove: _toolsReadOnly
                      ? null
                      : () => _removeHostedTool(tool),
                ),
            ],
          ),
        if (!_toolsReadOnly) ...[
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Container(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.centerLeft,
                  decoration: BoxDecoration(
                    color: dwo.glassInset,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: dwo.borderSoft,
                      width: DwoMetrics.hairlineOf(context),
                    ),
                  ),
                  child: TextField(
                    key: const ValueKey('hosted-tool-input'),
                    contextMenuBuilder: dwoEditableContextMenu,
                    controller: _toolInput,
                    cursorColor: dwo.accent,
                    style: DwoText.shellSectionDialogInput.copyWith(
                      fontFamilyFallback: DwoFonts.monoFallback,
                      color: dwo.textPrimary,
                    ),
                    onChanged: (_) {
                      if (_toolError != null) setState(() => _toolError = null);
                    },
                    onSubmitted: _addHostedTool,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: context.tr('新建供应商工具'),
                      hintStyle: DwoText.shellSectionDialogInput.copyWith(
                        color: dwo.textDisabled,
                      ),
                    ),
                  ),
                ),
              ),
              DwoButton(
                key: const ValueKey('add-hosted-tool-btn'),
                label: context.tr('添加'),
                variant: DwoButtonVariant.glass,
                size: DwoButtonSize.compact,
                onPressed: () => _addHostedTool(_toolInput.text),
              ),
            ],
          ),
          if (_toolError case final err?)
            Text(err, style: DwoText.bodySmall.copyWith(color: dwo.danger)),
        ],
      ],
    );
  }

  Widget _drawerHeader(
    BuildContext context,
    dynamic dwo, {
    required String title,
    String? hint,
    bool readOnly = false,
    Key? resetKey,
    VoidCallback? onReset,
    Widget? extraAction,
  }) {
    return Row(
      spacing: 6,
      children: [
        Text(
          title,
          style: DwoText.sectionTitle.copyWith(color: dwo.textPrimary),
        ),
        if (readOnly)
          Text(
            context.tr('只读'),
            style: DwoText.bodySmall.copyWith(color: dwo.textDisabled),
          )
        else if (hint != null)
          Flexible(
            child: Text(
              hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.bodySmall.copyWith(color: dwo.textDisabled),
            ),
          ),
        const Spacer(),
        ?extraAction,
        if (onReset != null)
          _InlineResetLink(key: resetKey, onPressed: onReset),
      ],
    );
  }

  Widget _buildCacheKeyRow(
    BuildContext context,
    dynamic dwo,
    DwoL10n l10n,
    bool narrow,
  ) {
    final configured = _configuredCacheKey;
    final segment = _customCacheMode
        ? '__custom__'
        : (configured == 'session' ? 'session' : 'off');
    final overridden = !family && draft.value.containsKey('promptCacheKey');

    final labelRow = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        Text(
          context.tr('缓存提示键'),
          style: DwoText.shellSectionDialogLabel.copyWith(
            color: dwo.textSecondary,
          ),
        ),
        if (overridden)
          Tooltip(
            message: context.tr('恢复默认'),
            child: DwoIconButton(
              key: const ValueKey('reset-parameter-缓存提示键'),
              icon: FLucideIcons.rotateCcw,
              variant: DwoIconButtonVariant.plain,
              size: 20,
              iconSize: 12,
              color: dwo.textSecondary,
              onPressed: () {
                setState(() {
                  _customCacheMode = false;
                  _cacheError = null;
                  _customCacheInput.clear();
                });
                _resetKey('promptCacheKey');
              },
            ),
          ),
      ],
    );

    final control = CatalogSegmentedBar<String>(
      key: const ValueKey('prompt-cache-key-select'),
      value: segment,
      compact: true,
      height: 32,
      horizontalPadding: 11,
      items: [
        CatalogSegmentItem(
          itemKey: const ValueKey('prompt-cache-key-option-none'),
          value: 'off',
          label: context.tr('关闭'),
        ),
        CatalogSegmentItem(
          itemKey: const ValueKey('prompt-cache-key-option-session'),
          value: 'session',
          label: context.tr('按会话'),
        ),
        CatalogSegmentItem(
          itemKey: const ValueKey('prompt-cache-key-option-__custom__'),
          value: '__custom__',
          label: context.tr('固定值'),
        ),
      ],
      onChanged: _selectCacheSegment,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        if (narrow)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [labelRow, control],
          )
        else
          Row(children: [labelRow, const Spacer(), control]),
        if (_customCacheMode) ...[
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Container(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.centerLeft,
                  decoration: BoxDecoration(
                    color: dwo.brightness == Brightness.dark
                        ? dwo.glassInset
                        : dwo.glassFill,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: _cacheError != null ? dwo.danger : dwo.borderSoft,
                      width: DwoMetrics.hairlineOf(context),
                    ),
                  ),
                  child: TextField(
                    key: const ValueKey('prompt-cache-key-input'),
                    contextMenuBuilder: dwoEditableContextMenu,
                    controller: _customCacheInput,
                    cursorColor: dwo.accent,
                    style: DwoText.shellSectionDialogInput.copyWith(
                      fontFamilyFallback: DwoFonts.monoFallback,
                      color: dwo.textPrimary,
                    ),
                    onChanged: (_) {
                      if (_cacheError != null) {
                        setState(() => _cacheError = null);
                      }
                    },
                    onSubmitted: _submitCustomCacheKey,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: context.tr('输入缓存提示键'),
                      hintStyle: DwoText.shellSectionDialogInput.copyWith(
                        color: dwo.textDisabled,
                      ),
                    ),
                  ),
                ),
              ),
              DwoButton(
                key: const ValueKey('prompt-cache-key-apply'),
                label: context.tr('应用'),
                variant: DwoButtonVariant.glass,
                size: DwoButtonSize.compact,
                onPressed: () => _submitCustomCacheKey(_customCacheInput.text),
              ),
            ],
          ),
          if (_cacheError case final err?)
            Text(err, style: DwoText.bodySmall.copyWith(color: dwo.danger)),
        ],
      ],
    );
  }

  Widget _buildSamplingSection(
    BuildContext context,
    dynamic dwo,
    bool hasOverride,
    bool narrow,
  ) {
    final extraRaw = draft.value['extraBody'];
    final extraText = extraRaw is String
        ? extraRaw
        : (extraRaw == null ? '' : jsonEncode(extraRaw));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        GestureDetector(
          key: const ValueKey('provider-model-parameters'),
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _samplingExpanded = !_samplingExpanded),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                spacing: 6,
                children: [
                  Text(
                    context.tr('采样与 Extra Body'),
                    style: DwoText.shellSectionDialogLabel.copyWith(
                      color: dwo.textSecondary,
                    ),
                  ),
                  if (hasOverride)
                    Container(
                      width: 5.5,
                      height: 5.5,
                      decoration: BoxDecoration(
                        color: dwo.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  const Spacer(),
                  Icon(
                    _samplingExpanded
                        ? FLucideIcons.chevronUp
                        : FLucideIcons.chevronDown,
                    size: 14,
                    color: dwo.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_samplingExpanded) ...[
          _ResponsiveRow(
            narrow: narrow,
            children: [
              _FieldCell(
                label: context.tr('温度'),
                onReset: draft.value.containsKey('temperature')
                    ? () => _resetKey('temperature')
                    : null,
                child: CatalogCompactInput(
                  value: draft.value['temperature']?.toString() ?? '',
                  mono: true,
                  hint: context.tr('默认'),
                  onChanged: (v) => _optional('temperature', v),
                ),
              ),
              _FieldCell(
                label: 'Top P',
                onReset: draft.value.containsKey('topP')
                    ? () => _resetKey('topP')
                    : null,
                child: CatalogCompactInput(
                  value: draft.value['topP']?.toString() ?? '',
                  mono: true,
                  hint: context.tr('默认'),
                  onChanged: (v) => _optional('topP', v),
                ),
              ),
            ],
          ),
          _FieldCell(
            label: 'Extra Body',
            onReset: draft.value.containsKey('extraBody')
                ? () => _resetKey('extraBody')
                : null,
            child: CatalogCompactInput(
              value: extraText,
              mono: true,
              hint: context.tr('跟随模型（JSON 对象）'),
              onChanged: (v) {
                if (v.trim().isEmpty) {
                  draft.value.remove('extraBody');
                  onChanged();
                  return;
                }
                try {
                  _set('extraBody', jsonDecode(v));
                } catch (_) {
                  _set('extraBody', v);
                }
              },
            ),
          ),
        ],
      ],
    );
  }
}

/// One model row inside the provider or family card: compact collapsed summary
/// (`name`, secondary `modelId`, `ctx / out`, positive capability glyphs) with
/// an expandable inline editor.
class ModelEditCard extends StatelessWidget {
  const ModelEditCard({
    super.key,
    required this.draft,
    required this.family,
    required this.onChanged,
    required this.expanded,
    required this.onToggle,
    this.selectable = false,
    this.canSelect = true,
    this.selected = false,
    this.onSelectToggle,
    this.hostedToolOptions = const [],
    this.providerHostedTools = const [],
    this.providerImageFileUrl,
    this.providerPromptCacheKey,
    this.defaultImageFileUrl = '',
    this.onRemove,
    this.onReset,
    this.readOnly = false,
    this.families = const [],
    this.templateCandidates = const [],
    this.onSelectTemplate,
    this.onDetachTemplate,
    this.isFallbackTemplate = false,
  });

  final ModelEditDraft draft;
  final bool family;
  final VoidCallback onChanged;
  final bool expanded;
  final VoidCallback onToggle;
  final bool selectable;
  final bool canSelect;
  final bool selected;
  final VoidCallback? onSelectToggle;
  final List<String> hostedToolOptions;
  final List<String> providerHostedTools;
  final String? providerImageFileUrl;
  final String? providerPromptCacheKey;
  final String defaultImageFileUrl;
  final VoidCallback? onRemove;
  final VoidCallback? onReset;
  final bool readOnly;
  final List<ModelFamilyEntry> families;
  final List<Map<String, Object?>> templateCandidates;
  final ValueChanged<String>? onSelectTemplate;
  final VoidCallback? onDetachTemplate;
  final bool isFallbackTemplate;

  ModelEntry? get _base {
    if (family) return null;
    final profile = draft.value['profile'];
    for (final entry in families) {
      for (final model in entry.models) {
        if ('${entry.label}/${model.requestId}' == profile) return model;
      }
    }
    final fallback = draft.baseModel;
    if (fallback != null && fallback.profile == profile) return fallback;
    return null;
  }

  String _title(BuildContext context) {
    if (draft.name.trim().isEmpty) return context.tr('新建模型');
    if (!family) return draft.name;
    final name = draft.value['modelName']?.toString().trim() ?? '';
    return name.isNotEmpty ? name : draft.name;
  }

  String _secondaryId(String title) {
    final id = family
        ? (draft.isNew ? draft.name.trim() : draft.originalId.trim())
        : (draft.value['modelId']?.toString().trim() ?? '');
    if (id.isEmpty || id == title.trim()) return '';
    return id;
  }

  String _tokenSummary(ModelEntry? base) {
    final ctx =
        parseLeadingTokens(draft.value['contextWindowTokens']) ??
        parseLeadingTokens(base?.context) ??
        parseLeadingTokens(draft.contextSummary);
    final out =
        parseLeadingTokens(draft.value['maxOutputTokens']) ??
        parseLeadingTokens(base?.maxOutput);
    if (ctx == null && out == null) return '';
    if (ctx != null && out != null) {
      return '${formatCompactTokens(ctx)} / ${formatCompactTokens(out)}';
    }
    return formatCompactTokens(ctx ?? out!);
  }

  String _sourceLabel(BuildContext context, ModelEntry? base) {
    final l10n = DwoL10n.of(context);
    if (family) {
      if (readOnly) return context.tr('官方模型 · 只读');
      return draft.isNew
          ? context.tr('新家族模型')
          : context.tr('模型库参数 · 修改后写入 model-extra');
    }
    final profile = draft.value['profile']?.toString().trim() ?? '';
    if (isFallbackTemplate) {
      if (profile.isEmpty) {
        return context.tr('兜底模板 · 可切换为现成预设模板');
      }
      return l10n.isEnglish ? 'Fallback $profile' : '兜底模板 $profile';
    }
    if (base != null && profile.isNotEmpty) {
      return l10n.isEnglish ? 'Preset $profile' : '预设 $profile';
    }
    return context.tr('自定义家族模型');
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final base = _base;
    final title = _title(context);
    final secondaryId = _secondaryId(title);
    final tokens = _tokenSummary(base);
    final caps = draft.value.containsKey('capabilities')
        ? capabilitiesFromWire(draft.value)
        : (
            image: base?.image ?? false,
            audio: base?.audio ?? false,
            video: base?.video ?? false,
          );
    final hasFileRef =
        !family &&
        caps.image &&
        ((draft.value.containsKey('imageFileUrl')
                ? (draft.value['imageFileUrl']?.toString().trim() ?? '')
                : (providerImageFileUrl?.trim() ?? ''))
            .isNotEmpty);
    final hasReasoningOverride =
        draft.value.containsKey('reasoning') ||
        draft.value.containsKey('reasoningEfforts');
    final efforts = hasReasoningOverride
        ? reasoningFromWire(draft.value).efforts
        : (base?.efforts ?? const <String>[]);
    final tools = family
        ? const <String>[]
        : (draft.value.containsKey('hostedTools')
              ? (draft.value['hostedTools'] as List? ?? const [])
                    .whereType<String>()
                    .toList()
              : providerHostedTools);

    final showExpanded = expanded && !selectable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ModelRowHeader(
          rowKey: selectable
              ? ValueKey('select-model-${draft.originalId}')
              : null,
          title: title,
          secondaryId: secondaryId,
          tokens: tokens,
          hasImage: caps.image,
          hasAudio: caps.audio,
          hasVideo: caps.video,
          hasFileRef: hasFileRef,
          hasThinking: efforts.isNotEmpty,
          hostedToolCount: tools.length,
          expanded: showExpanded,
          selectable: selectable,
          canSelect: canSelect,
          selected: selected,
          isFallbackTemplate: isFallbackTemplate,
          onPressed: selectable ? onSelectToggle : onToggle,
        ),
        if (showExpanded)
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            decoration: BoxDecoration(
              color: dwo.glassInset,
              border: Border(
                top: BorderSide(
                  color: dwo.borderSoft,
                  width: DwoMetrics.hairlineOf(context),
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                ModelEditorFields(
                  draft: draft,
                  family: family,
                  hostedToolOptions: hostedToolOptions,
                  providerHostedTools: providerHostedTools,
                  providerImageFileUrl: providerImageFileUrl,
                  providerPromptCacheKey: providerPromptCacheKey,
                  families: families,
                  templateCandidates: templateCandidates,
                  onSelectTemplate: onSelectTemplate,
                  onDetachTemplate: onDetachTemplate,
                  isFallbackTemplate: isFallbackTemplate,
                  defaultImageFileUrl: defaultImageFileUrl,
                  readOnly: readOnly,
                  onChanged: onChanged,
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(
                    spacing: 10,
                    children: [
                      Expanded(
                        child: Text(
                          _sourceLabel(context, base),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.bodySmall.copyWith(
                            fontFamilyFallback: DwoFonts.monoFallback,
                            color: dwo.textDisabled,
                          ),
                        ),
                      ),
                      if (onReset != null)
                        _QuietFooterAction(
                          key: ValueKey('reset-model-${draft.originalId}'),
                          icon: FLucideIcons.rotateCcw,
                          label: context.tr('重置'),
                          color: dwo.textSecondary,
                          hoverColor: dwo.textPrimary,
                          onTap: onReset!,
                        ),
                      if (onRemove != null)
                        _QuietFooterAction(
                          key: ValueKey('delete-model-${draft.originalId}'),
                          icon: FLucideIcons.trash2,
                          label: context.tr('移除'),
                          color: dwo.dangerAction.withValues(alpha: 0.86),
                          hoverColor: dwo.dangerAction,
                          onTap: onRemove!,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _ModelRowHeader extends StatefulWidget {
  const _ModelRowHeader({
    this.rowKey,
    required this.title,
    required this.secondaryId,
    required this.tokens,
    required this.hasImage,
    required this.hasAudio,
    required this.hasVideo,
    required this.hasFileRef,
    required this.hasThinking,
    required this.hostedToolCount,
    required this.expanded,
    required this.selectable,
    required this.canSelect,
    required this.selected,
    required this.isFallbackTemplate,
    required this.onPressed,
  });

  final Key? rowKey;
  final String title;
  final String secondaryId;
  final String tokens;
  final bool hasImage;
  final bool hasAudio;
  final bool hasVideo;
  final bool hasFileRef;
  final bool hasThinking;
  final int hostedToolCount;
  final bool expanded;
  final bool selectable;
  final bool canSelect;
  final bool selected;
  final bool isFallbackTemplate;
  final VoidCallback? onPressed;

  @override
  State<_ModelRowHeader> createState() => _ModelRowHeaderState();
}

class _ModelRowHeaderState extends State<_ModelRowHeader> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final interactive = !widget.selectable || widget.canSelect;
    final isDark = dwo.brightness == Brightness.dark;
    final bgColor = widget.selectable && widget.selected
        ? dwo.accent.withValues(alpha: isDark ? 0.14 : 0.08)
        : (_hovered && !widget.expanded && interactive
              ? dwo.menuHover
              : Colors.transparent);
    final rowContent = Container(
      key: widget.rowKey,
      constraints: const BoxConstraints(
        minHeight: DwoMetrics.settingsListRowHeight,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      color: bgColor,
      child: Row(
        spacing: 10,
        children: [
          if (widget.selectable)
            widget.canSelect
                ? Icon(
                    widget.selected
                        ? FLucideIcons.squareCheck
                        : FLucideIcons.square,
                    size: 16,
                    color: widget.selected ? dwo.accent : dwo.textSecondary,
                  )
                : Tooltip(
                    message: context.tr('模型库内置模型不可移除'),
                    child: Icon(
                      FLucideIcons.lock,
                      size: 14,
                      color: dwo.textDisabled,
                    ),
                  ),
          Expanded(
            child: Row(
              spacing: 8,
              children: [
                Flexible(
                  child: Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.settingsRowTitle.copyWith(
                      color: dwo.textPrimary,
                    ),
                  ),
                ),
                if (widget.secondaryId.isNotEmpty)
                  Flexible(
                    child: Text(
                      widget.secondaryId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.bodySmall.copyWith(
                        fontFamilyFallback: DwoFonts.monoFallback,
                        color: dwo.textDisabled,
                      ),
                    ),
                  ),
                if (widget.isFallbackTemplate)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5.5,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: dwo.warning.withValues(
                        alpha: isDark ? 0.16 : 0.12,
                      ),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      context.tr('兜底'),
                      style: DwoText.bodySmall.copyWith(
                        fontSize: 10.5,
                        height: 1.2,
                        fontWeight: FontWeight.w500,
                        color: dwo.warning,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (widget.tokens.isNotEmpty)
            Text(
              widget.tokens,
              style: DwoText.bodySmall.copyWith(
                fontFamilyFallback: DwoFonts.monoFallback,
                color: dwo.textSecondary,
              ),
            ),
          CatalogCapabilityIcons(
            hasImage: widget.hasImage,
            hasAudio: widget.hasAudio,
            hasVideo: widget.hasVideo,
            hasFileRef: widget.hasFileRef,
            hasThinking: widget.hasThinking,
            hostedToolCount: widget.hostedToolCount,
            iconSize: 14,
            spacing: 6,
          ),
          if (!widget.selectable)
            Icon(
              widget.expanded
                  ? FLucideIcons.chevronUp
                  : FLucideIcons.chevronDown,
              size: 16,
              color: dwo.textSecondary,
            ),
        ],
      ),
    );
    return Semantics(
      button: interactive,
      selected: widget.selectable ? widget.selected : null,
      child: MouseRegion(
        cursor: interactive
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: interactive ? widget.onPressed : null,
          child: Opacity(opacity: interactive ? 1.0 : 0.52, child: rowContent),
        ),
      ),
    );
  }
}

class _TemplatePickerTrigger extends StatefulWidget {
  const _TemplatePickerTrigger({
    required this.buttonKey,
    required this.primaryText,
    required this.secondaryText,
    required this.isUnbound,
    required this.isFallback,
    required this.enabled,
    required this.onTap,
  });

  final Key buttonKey;
  final String primaryText;
  final String secondaryText;
  final bool isUnbound;
  final bool isFallback;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_TemplatePickerTrigger> createState() => _TemplatePickerTriggerState();
}

class _TemplatePickerTriggerState extends State<_TemplatePickerTrigger> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = dwo.brightness == Brightness.dark;
    return MouseRegion(
      cursor: widget.enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: widget.buttonKey,
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        child: Container(
          height: DwoMetrics.settingsDetailInputHeight,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: _hovered && widget.enabled ? dwo.menuHover : dwo.glassInset,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _hovered && widget.enabled
                  ? dwo.accent.withValues(alpha: 0.45)
                  : dwo.borderSoft,
              width: DwoMetrics.hairlineOf(context),
            ),
          ),
          child: Row(
            spacing: 8,
            children: [
              if (widget.isUnbound || widget.isFallback)
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: dwo.warning,
                    shape: BoxShape.circle,
                  ),
                ),
              Flexible(
                child: Text(
                  widget.primaryText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.bodySmall.copyWith(
                    color: widget.isUnbound
                        ? dwo.textSecondary
                        : dwo.textPrimary,
                  ),
                ),
              ),
              if (widget.secondaryText.isNotEmpty)
                Flexible(
                  child: Text(
                    widget.secondaryText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.bodySmall.copyWith(
                      fontFamilyFallback: DwoFonts.monoFallback,
                      color: dwo.textDisabled,
                    ),
                  ),
                ),
              if (widget.isFallback && !widget.isUnbound)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: dwo.warning.withValues(alpha: isDark ? 0.16 : 0.12),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    context.tr('兜底'),
                    style: DwoText.bodySmall.copyWith(
                      fontSize: 10.5,
                      height: 1.2,
                      fontWeight: FontWeight.w500,
                      color: dwo.warning,
                    ),
                  ),
                ),
              const Spacer(),
              Icon(
                FLucideIcons.chevronDown,
                size: 13.5,
                color: dwo.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FieldCell extends StatelessWidget {
  const _FieldCell({required this.label, required this.child, this.onReset});

  final String label;
  final Widget child;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Column(
      key: ValueKey('field-$label'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 5,
      children: [
        SizedBox(
          height: 20,
          child: Row(
            spacing: 4,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.shellSectionDialogLabel.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ),
              if (onReset != null)
                Tooltip(
                  message: context.tr('恢复默认'),
                  child: DwoIconButton(
                    key: ValueKey('reset-parameter-$label'),
                    icon: FLucideIcons.rotateCcw,
                    variant: DwoIconButtonVariant.plain,
                    size: 18,
                    iconSize: 11,
                    color: dwo.textSecondary,
                    onPressed: onReset,
                  ),
                ),
            ],
          ),
        ),
        child,
      ],
    );
  }
}

class _ResponsiveRow extends StatelessWidget {
  const _ResponsiveRow({required this.narrow, required this.children});

  final bool narrow;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (narrow) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: children,
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [for (final child in children) Expanded(child: child)],
    );
  }
}

class _CapabilityPill extends StatefulWidget {
  const _CapabilityPill({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.positive,
    required this.open,
    required this.overridden,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool positive;
  final bool open;
  final bool overridden;
  final VoidCallback onTap;

  @override
  State<_CapabilityPill> createState() => _CapabilityPillState();
}

class _CapabilityPillState extends State<_CapabilityPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = dwo.brightness == Brightness.dark;
    final bg = widget.open
        ? dwo.badgeDefaultFill
        : (_hovered ? dwo.menuHover : (isDark ? dwo.rowFill : dwo.glassFill));
    final border = widget.open
        ? dwo.accent.withValues(alpha: isDark ? 0.72 : 0.58)
        : dwo.borderSoft;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: border,
              width: widget.open ? 1 : DwoMetrics.hairlineOf(context),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 3,
            children: [
              Row(
                spacing: 5,
                children: [
                  Icon(
                    widget.icon,
                    size: 13.5,
                    color: widget.open || widget.positive
                        ? dwo.accent
                        : dwo.textSecondary,
                  ),
                  Flexible(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.shellMenuSection.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                  if (widget.overridden)
                    Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: dwo.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.buttonSmall.copyWith(
                        color: widget.positive
                            ? dwo.textPrimary
                            : dwo.textSecondary,
                      ),
                    ),
                  ),
                  Icon(
                    widget.open
                        ? FLucideIcons.chevronUp
                        : FLucideIcons.chevronDown,
                    size: 14,
                    color: dwo.textDisabled,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectableChip extends StatefulWidget {
  const _SelectableChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.enabled = true,
    this.compact = false,
    this.removeKey,
    this.onRemove,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool enabled;
  final bool compact;
  final Key? removeKey;
  final VoidCallback? onRemove;

  @override
  State<_SelectableChip> createState() => _SelectableChipState();
}

class _SelectableChipState extends State<_SelectableChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final bg = widget.selected
        ? dwo.badgeDefaultFill
        : (_hovered && widget.enabled ? dwo.menuHover : dwo.glassTrack);
    final border = widget.selected
        ? dwo.accent.withValues(alpha: 0.45)
        : dwo.borderSoft;
    final fg = widget.selected ? dwo.badgeDefaultForeground : dwo.textSecondary;

    return Opacity(
      opacity: widget.enabled ? 1.0 : 0.6,
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Container(
          height: widget.compact ? 28 : 30,
          padding: EdgeInsets.only(
            left: widget.compact ? 9 : 11,
            right: widget.onRemove != null ? 6 : (widget.compact ? 9 : 11),
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: border,
              width: DwoMetrics.hairlineOf(context),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.enabled ? widget.onTap : null,
                child: Text(
                  widget.label,
                  style: DwoText.settingsChipLabel.copyWith(
                    fontWeight: widget.selected
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: fg,
                  ),
                ),
              ),
              if (widget.onRemove case final onRemove?)
                GestureDetector(
                  key: widget.removeKey,
                  behavior: HitTestBehavior.opaque,
                  onTap: onRemove,
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(
                      FLucideIcons.x,
                      size: 11.5,
                      color: fg.withValues(alpha: 0.8),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InlineResetLink extends StatelessWidget {
  const _InlineResetLink({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 3,
          children: [
            Icon(FLucideIcons.rotateCcw, size: 13, color: dwo.accent),
            Text(
              context.tr('恢复默认'),
              style: DwoText.button.copyWith(color: dwo.accent),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuietFooterAction extends StatefulWidget {
  const _QuietFooterAction({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.hoverColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final Color hoverColor;
  final VoidCallback onTap;

  @override
  State<_QuietFooterAction> createState() => _QuietFooterActionState();
}

class _QuietFooterActionState extends State<_QuietFooterAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final fg = _hovered ? widget.hoverColor : widget.color;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          decoration: BoxDecoration(
            color: _hovered ? dwo.rowFill : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Icon(widget.icon, size: 13, color: fg),
              Text(widget.label, style: DwoText.button.copyWith(color: fg)),
            ],
          ),
        ),
      ),
    );
  }
}
