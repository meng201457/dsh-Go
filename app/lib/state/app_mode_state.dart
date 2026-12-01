// 模式: what the app is for right now — 工作 (the DSH chat, in either 界面),
// 伙伴 (the companion room) or 酒馆 (role play, docs/design/roleplay.md).
// 工作 is the home; the other two are full pages over it, so everything the
// home keeps running (links, shares, updates, notifications) keeps running.
//
// [AppModeState.startup] is kept: the next launch opens straight into that
// mode (lib/ui/modes/mode_switch.dart). Not to be confused with 界面
// (ui_mode_state.dart), which picks how 工作 is drawn.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'build_features.dart';

enum AppMode { work, companion, tavern }

/// 这个构建提供的模式：瘦身包没有酒馆。
const List<AppMode> appModes = [
  AppMode.work,
  AppMode.companion,
  if (tavernAvailable) AppMode.tavern,
];

class AppModeState {
  const AppModeState({this.startup = AppMode.work, this.loaded = false});

  /// The mode a launch opens in.
  final AppMode startup;
  final bool loaded;
}

class AppModeController extends Notifier<AppModeState> {
  static const key = 'app_mode.startup';

  @override
  AppModeState build() {
    unawaited(_load());
    return const AppModeState();
  }

  Future<void> _load() async {
    var startup = AppMode.work;
    try {
      final prefs = await SharedPreferences.getInstance();
      startup = AppMode.values.asNameMap()[prefs.getString(key)] ?? AppMode.work;
      // 完整版存下的 酒馆 启动模式不能把瘦身包带进没有的页面。
      if (!appModes.contains(startup)) startup = AppMode.work;
    } catch (_) {
      // No preferences backend (tests) or an unreadable store: 工作.
    }
    // A choice made while reading back wins over the stored value.
    if (!state.loaded) state = AppModeState(startup: startup, loaded: true);
  }

  Future<void> setStartup(AppMode mode) async {
    if (!appModes.contains(mode)) return;
    state = AppModeState(startup: mode, loaded: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, mode.name);
    } catch (_) {}
  }
}

final appModeProvider = NotifierProvider<AppModeController, AppModeState>(AppModeController.new);
