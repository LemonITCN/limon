# 本地补丁版 flutter_inappwebview_android 1.1.3（Apache-2.0，原作者 Lorenzo Pichilli）

pub.dev 上 1.1.3 是最新正式版，它的 android/build.gradle 用 `getDefaultProguardFile('proguard-android.txt')`，
AGP 9 起不再支持，安卓构建直接失败。这里只把两处改成 `proguard-android-optimize.txt`，其余与原包一致。
上游出了修好的正式版后删掉本目录和 pubspec.yaml 里的 dependency_overrides。
