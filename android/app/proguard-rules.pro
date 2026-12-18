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
