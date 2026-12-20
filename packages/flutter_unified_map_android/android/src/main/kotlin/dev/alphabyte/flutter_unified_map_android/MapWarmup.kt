package dev.alphabyte.flutter_unified_map_android

import android.content.Context
import com.google.android.gms.maps.MapView
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** A channel of its own: the Pigeon schema is shared with Apple, where there is nothing to warm up. */
class MapWarmup(private val context: Context) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "warmup") return result.notImplemented()
        try {
            // Without a key or Play services no MapView may be created; the map itself reports why.
            if (MapAvailability.check(context) == null) warmup()
            result.success(null)
        } catch (e: Exception) {
            result.error("warmup", e.toString(), null)
        }
    }

    /** The SDK only does its slow first initialisation for a MapView that goes through its lifecycle. */
    private fun warmup() {
        MapView(context).apply {
            onCreate(null)
            onResume()
            onPause()
            onDestroy()
        }
    }

    companion object {
        const val CHANNEL = "flutter_unified_map_android/warmup"
    }
}
