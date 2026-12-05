# uniffi 生成的绑定通过 JNA 反射调用本地库：保留 JNA 与生成代码
-keep class com.sun.jna.** { *; }
-keepclassmembers class * extends com.sun.jna.** { public *; }
-dontwarn java.awt.**
-dontwarn com.sun.jna.**
-keep class cn.lemonit.limon.core.** { *; }

# kotlinx.serialization
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.**
-keepclassmembers class kotlinx.serialization.json.** { *** Companion; }
-keepclasseswithmembers class kotlinx.serialization.json.** { kotlinx.serialization.KSerializer serializer(...); }
-keep,includedescriptorclasses class cn.lemonit.limon.**$$serializer { *; }
-keepclassmembers class cn.lemonit.limon.** { *** Companion; }
-keepclasseswithmembers class cn.lemonit.limon.** { kotlinx.serialization.KSerializer serializer(...); }

# 网页视图的 JS 接口
-keepclassmembers class * { @android.webkit.JavascriptInterface <methods>; }

# BouncyCastle 只用 Ed25519 轻量 API
-dontwarn org.bouncycastle.**
