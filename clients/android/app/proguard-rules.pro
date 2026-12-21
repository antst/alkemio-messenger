# Keep UniFFI / JNA native interface classes intact
-keep class com.sun.jna.** { *; }
-keep class * implements com.sun.jna.** { *; }
-keep class uniffi.alkemio_ffi.** { *; }
