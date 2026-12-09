/// Limon 鸿蒙端平台能力的原生实现（ArkTS，在 ohos/ 里）。
///
/// 只在鸿蒙构建时加进依赖（control/flutter/ohos/pubspec_overlay.yaml），主工程与其他平台不依赖它。
/// Dart 侧的调用在主工程 lib/platform/ohos.dart（通道 `cn.lemonit.limon/ohos`）；另外原生侧直接实现了
/// flutter_secure_storage、package_info_plus、share_plus、gal 的默认通道，这几个插件的 Dart 代码不用改。
library;
