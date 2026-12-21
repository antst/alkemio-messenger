# Keep UniFFI / JNA native interface classes intact
-keep class com.sun.jna.** { *; }
-keep class * implements com.sun.jna.** { *; }
-keep class uniffi.alkemio_ffi.** { *; }
-dontwarn com.sun.jna.**
-dontwarn java.awt.**

# Keep LiveKit Android SDK, WebRTC JNI bindings, and Protobuf signaling messages
-keep class io.livekit.android.** { *; }
-keep class livekit.** { *; }
-keep class org.webrtc.** { *; }
-keep class livekit.org.webrtc.** { *; }
-keep class com.google.protobuf.** { *; }
-dontwarn livekit.org.webrtc.**
-dontwarn livekit.org.jni_zero.**
-dontwarn org.webrtc.**
-dontwarn io.livekit.android.**
-dontwarn okhttp3.**
-dontwarn okio.**

# Keep Android service / application entrypoints
-keep class io.alkem.messenger.AlkemioApplication { *; }
-keep class io.alkem.messenger.MainActivity { *; }
-keep class io.alkem.messenger.platform.CallForegroundService { *; }
