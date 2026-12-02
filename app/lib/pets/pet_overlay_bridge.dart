// Feeds the out-of-app overlay (`dsh/pet_overlay`) every new [PetState].

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../companion/companion_float.dart';
import '../state/android_features.dart';
import '../state/live_activity_state.dart';
import '../state/notify_state.dart';
import 'overlay_channel.dart';
import 'pet_overlay_actions.dart';
import 'pet_signals.dart';
import 'pet_state.dart';

/// Where states go: the overlay's channel (`dsh/pet_overlay`).
final petOverlayPushProvider = Provider<Future<void> Function(PetState state)>(
  (ref) => ref.watch(petOverlayChannelProvider).push,
);

/// Watch it to keep the overlay fed: pushes the state on start and on every
/// change (equal states are not pushed twice). Failures are dropped: no
/// native side in tests, or the overlay is off.
final petOverlayBridgeProvider = Provider<void>((ref) {
  ref.watch(companionFloatProvider.notifier);
  ref.watch(petOverlayActionBridgeProvider);
  // The status bar's live activity tells the same state in words.
  ref.watch(liveActivityBridgeProvider);
  // 停止 on the iOS live activity is the pet's own stop, with its checks.
  if (ref.read(operatingSystemProvider) == 'ios') {
    ref
        .read(notifyChannelProvider)
        .onLiveStop(
          (host, session) async =>
              await ref
                  .read(petOverlayActionsProvider)
                  .handle(MethodCall('stop', {'host': host, 'sessionId': session})) ==
              true,
        );
  }
  ref.listen<PetState>(petStateProvider, (previous, next) {
    if (previous == next) return;
    final push = ref.read(petOverlayPushProvider);
    unawaited(() async {
      try {
        await push(next);
      } catch (_) {}
    }());
  }, fireImmediately: true);
});

/// Keeps [petOverlayBridgeProvider] alive where it is mounted (the home
/// shell, so the overlay is fed in both 原生 and 网页 modes). Draws nothing.
class PetOverlayBridge extends ConsumerStatefulWidget {
  const PetOverlayBridge({super.key});
  @override
  ConsumerState<PetOverlayBridge> createState() => _PetOverlayBridgeState();
}

// 瘦身包不带声音：朗读/语音通话/本机语音模型已删除，悬浮麦克风的兜底对话
// （voiceFallback）一并移除，这里只负责把状态喂给它。
class _PetOverlayBridgeState extends ConsumerState<PetOverlayBridge> {
  @override
  Widget build(BuildContext context) {
    ref.listen<void>(petOverlayBridgeProvider, (_, _) {});
    return const SizedBox.shrink();
  }
}
