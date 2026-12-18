# Shizuku starts FileService in its own process by class name and calls its
# constructor by reflection, so keep it and its AIDL interface intact.
-keep class io.github.branded4lifee.kotormodmanager.FileService { *; }
-keep class io.github.branded4lifee.kotormodmanager.IFileService { *; }
-keep class io.github.branded4lifee.kotormodmanager.IFileService$* { *; }
-keep class rikka.shizuku.** { *; }

# Flutter references Play Core for deferred components, which this app doesn't use.
-dontwarn com.google.android.play.core.**

# Archive readers. commons-compress and junrar refer to optional codecs and
# logging that this app doesn't ship.
-keep class org.apache.commons.compress.archivers.sevenz.** { *; }
-keep class org.tukaani.xz.** { *; }
-dontwarn org.brotli.**
-dontwarn com.github.luben.zstd.**
-dontwarn org.objectweb.asm.**
-dontwarn org.slf4j.**
-dontwarn org.osgi.**
-dontwarn java.lang.ProcessHandle
-dontwarn java.lang.management.**
-dontwarn javax.annotation.**

# Built-in Wireless debugging. The helper is started by class name with
# app_process; libadb, its SPAKE2 code and Conscrypt use JNI and reflection.
-keep class io.github.branded4lifee.kotormodmanager.HelperMain { *; }
-keep class io.github.branded4lifee.kotormodmanager.Wire { *; }
-keep class io.github.muntashirakon.** { *; }
-keep class org.conscrypt.** { *; }
-keep class org.bouncycastle.** { *; }
-dontwarn io.github.muntashirakon.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn com.android.org.conscrypt.**
-dontwarn org.apache.harmony.xnet.provider.jsse.**

# 7-Zip (RAR 5) is native code that calls back into its Java classes by name.
-keep class net.sf.sevenzipjbinding.** { *; }
-dontwarn net.sf.sevenzipjbinding.**
