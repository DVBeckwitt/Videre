package com.ryanheise.just_audio;

import android.content.Context;
import androidx.annotation.NonNull;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngine.EngineLifecycleListener;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/**
 * JustAudioPlugin
 */
public class JustAudioPlugin implements FlutterPlugin {
    private MethodChannel channel;
    private MainMethodCallHandler methodCallHandler;
    private final EngineLifecycleListener lifecycle = new EngineLifecycleListener() {
        @Override
        public void onPreEngineRestart() {
            methodCallHandler.dispose();
        }

        @Override
        public void onEngineWillDestroy() {
            // Flutter detaches the plugin after this callback.
        }
    };

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        Context applicationContext = binding.getApplicationContext();
        BinaryMessenger messenger = binding.getBinaryMessenger();
        methodCallHandler = new MainMethodCallHandler(applicationContext, messenger);

        channel = new MethodChannel(messenger, "com.ryanheise.just_audio.methods");
        channel.setMethodCallHandler(methodCallHandler);
        @SuppressWarnings("deprecation")
        FlutterEngine engine = binding.getFlutterEngine();
        engine.addEngineLifecycleListener(lifecycle);
    }

    @Override
    @SuppressWarnings("deprecation")
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        binding.getFlutterEngine().removeEngineLifecycleListener(lifecycle);
        channel.setMethodCallHandler(null);
        methodCallHandler.detach();
        methodCallHandler = null;
        channel = null;
    }
}
