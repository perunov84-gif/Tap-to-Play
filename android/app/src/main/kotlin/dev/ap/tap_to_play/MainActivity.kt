package dev.ap.tap_to_play

import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity()
{
    override fun onCreate(state: android.os.Bundle?) {
        super.onCreate(state)
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }
}
