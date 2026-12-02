// What iOS calls things, and what it doesn't offer. Other platforms keep their wording.

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/chat/widgets/image_actions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// 瘦身包不带声音：朗读/语音通话/本机语音模型已删除，「语音」设置页的 iOS 文案
// 用例一并移除，这里只留还存在的 iOS 专属叫法。
void main() {
  testWidgets('a refused save asks for Photos on iOS', (tester) async {
    expect(gallerySaveErrorText('permission'), appL10n.iosPhotosDenied);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
