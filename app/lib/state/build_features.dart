// 瘦身包开关：只连远程主机，不带本机运行时产物，也不出现酒馆。
//
// 由 `tooling/build-apk.sh --no-runtime` 传入 `--dart-define=DSH_REMOTE_ONLY=true`。
// 不传时两个常量就是完整版 App 的值，所以普通构建、测试和已有行为都不变。

/// 只连远程主机的瘦身包。
const bool remoteOnlyBuild = bool.fromEnvironment('DSH_REMOTE_ONLY');

/// 酒馆是否可用：瘦身包不带它。
const bool tavernAvailable = !remoteOnlyBuild;

/// 声音与触感（lib/feel）：瘦身包关掉，不探测 dsh/feel、不加载音频。
const bool feelAvailable = !remoteOnlyBuild;
