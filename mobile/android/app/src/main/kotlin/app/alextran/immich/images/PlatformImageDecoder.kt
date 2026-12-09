package app.alextran.immich.images

import android.graphics.ImageDecoder
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.util.concurrent.Executors

class PlatformImageDecoder(messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
  companion object {
    const val CHANNEL = "immich/image_decoder"
  }

  private val channel = MethodChannel(messenger, CHANNEL)
  private val mainHandler = Handler(Looper.getMainLooper())
  private val executor = Executors.newSingleThreadExecutor { runnable -> Thread(runnable, "image-decoder") }

  init {
    channel.setMethodCallHandler(this)
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "decode" -> {
        val bytes = call.argument<ByteArray>("bytes")!!
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return result.success(null)
        executor.execute {
          val decoded = try {
            ImageDecoder.createSource(ByteBuffer.wrap(bytes)).decodeBitmap().toNativeBuffer()
          } catch (_: Throwable) {
            null
          }
          mainHandler.post { result.success(decoded) }
        }
      }
      else -> result.notImplemented()
    }
  }
}
