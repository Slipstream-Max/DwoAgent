import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:math' as math;

// `Scrollbar` 是 Material 那边的组件 —— 代码块那根滑块要用它。
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:window_manager/window_manager.dart';

import '../../../app_shell/client_platform.dart';
import '../../mobile/mobile_terminal.dart' show showMobileCommandOutput;
import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart' show daemonConnectionProvider;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_extent_sliver.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_field.dart' show DwoInput;
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../../design/components/dwo_scroll_to_selected.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_text_shimmer.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/components/dwo_search_field.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../notifications/window_focus.dart';
import '../../openui/document.dart';
import '../../openui/blocks.dart';
import '../../openui/book.dart';
import '../../openui/session.dart';
import '../../openui/toolbar.dart';
import '../../openui/view.dart';
import '../../openui/windows.dart';
import '../../settings/widget/dwo_font_scale.dart';
import '../../settings/widget/settings_model_picker.dart' show DwoModelPicker;
import '../data/chat_file_opener.dart';
import '../data/chat_trajectory.dart';
import '../data/workspace_opener.dart';
import '../model/chat_models.dart';
import '../model/composer_models.dart';
import '../model/shell_models.dart';
import '../model/workspace.dart';
import '../data/chat_file_transfer.dart';
import '../data/chat_presenter.dart' show collectBackgroundTasks;
import '../data/workspace_path_searcher.dart';
import '../state/session_artifacts.dart';
import '../../../storage/storage_providers.dart';
import 'workspace_tabs.dart';
import 'shell_split_surface.dart' show ShellSplitPane;
import '../state/chat_runtime.dart';
import '../state/chat_search.dart';
import '../state/chat_state.dart'
    show
        chatFindRequestsProvider,
        chatTurnRequestsProvider,
        chatForSessionProvider,
        effectiveTurnIndexProvider;
import '../state/composer_state.dart';
import '../state/model_directory.dart';
import '../state/mini_window.dart';
import '../state/shell_controller.dart';
import 'chat_code_text.dart';
import 'chat_find_bar.dart';
import 'chat_rail.dart';
import 'chat_copy_button.dart';
import 'chat_download.dart';
import 'chat_markdown.dart';
import 'chat_read_image.dart';
import 'chat_scrollbar.dart';
import 'chat_scroll_anchor.dart';
import 'chat_thought_viewport.dart';
import 'chat_tooltip.dart';
import '../../../l10n/dwo_l10n.dart';
import 'composer_attachments.dart';
import 'composer_action_button.dart' show ComposerActionButton;
import 'chat_session_capsule.dart';
import 'session_activity.dart'
    show approvalDotColor, watchSessionActivity, SessionActivity;
import '../dialog/edit_rewind_dialog.dart';
import 'permission_card.dart';
import 'questionnaire_card.dart';
import 'shell_composer.dart';
import 'shell_todo.dart';

part 'chat/chat_surface.dart';
part 'chat/workspace_views.dart';
part 'chat/workspace_menu.dart';
part 'chat/workspace_openui.dart';
part 'chat/chat_openui.dart';
part 'chat/workspace_review.dart';
part 'chat/workspace_terminal.dart';
part 'chat/workspace_btw.dart';
part 'chat/mini_session.dart';
part 'chat/chat_trajectory.dart';
part 'chat/chat_trajectory_review.dart';
part 'chat/chat_viewport.dart';
part 'chat/chat_turns.dart';
part 'chat/chat_time.dart';
part 'chat/chat_completed_turn.dart';
part 'chat/chat_blocks.dart';
part 'chat/chat_tools.dart';
part 'chat/chat_diffs.dart';
part 'chat/chat_changes_header.dart';
part 'chat/chat_terminal.dart';
