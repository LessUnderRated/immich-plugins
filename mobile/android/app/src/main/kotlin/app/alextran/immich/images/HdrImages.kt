package app.alextran.immich.images

import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.pm.ActivityInfo
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore.Images
import android.view.View
import android.widget.ImageView
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

class HdrImages(private val activity: Activity, messenger: BinaryMessenger) :
  PlatformViewFactory(StandardMessageCodec.INSTANCE), MethodChannel.MethodCallHandler {

  companion object {
    const val CHANNEL = "immich/hdr_images"
    const val VIEW_TYPE = "immich/hdr_image"
    private const val MAX_LONG_SIDE = 8192
    private const val MAX_PIXELS = 24_000_000.0
    private val GAINMAP_MIME_TYPES = setOf("image/jpeg", "image/heic", "image/heif", "image/avif")
    private val GAINMAP_EXTENSIONS = setOf("jpg", "jpeg", "heic", "heif", "avif")
  }

  private class Entry(val bitmap: Bitmap, var holders: Int)

  private val channel = MethodChannel(messenger, CHANNEL)
  private val mainHandler = Handler(Looper.getMainLooper())
  private val executor = Executors.newSingleThreadExecutor { runnable -> Thread(runnable, "hdr-images") }
  private val pending = ConcurrentHashMap.newKeySet<String>()
  private val prepared = HashMap<String, Entry>()
  private var attachedViews = 0
  private var colorModeBeforeHdr = ActivityInfo.COLOR_MODE_DEFAULT

  init {
    channel.setMethodCallHandler(this)
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "isSupported" -> result.success(isSupported())
      "prepare" -> {
        val handle = call.argument<String>("handle")!!
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE || !isSupported()) {
          return result.success(false)
        }
        prepare(handle, call.argument<String>("id"), call.argument<String>("path"), result)
      }
      "release" -> {
        release(call.argument<String>("handle")!!)
        result.success(null)
      }
      else -> result.notImplemented()
    }
  }

  override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
    val handle = (args as? Map<*, *>)?.get("handle") as? String
    val entry = handle?.let(prepared::get)
    entry?.let { it.holders++ }
    return HdrImageView(context, entry?.bitmap) {
      if (handle != null && entry != null) drop(handle, entry)
    }
  }

  private fun isSupported(): Boolean =
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && activity.display?.isHdrSdrRatioAvailable == true

  @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
  private fun prepare(handle: String, id: String?, path: String?, result: MethodChannel.Result) {
    pending.add(handle)
    executor.execute {
      val bitmap = if (handle in pending) {
        try {
          decodeWithGainmap(id, path)
        } catch (_: Throwable) {
          null
        }
      } else {
        null
      }
      mainHandler.post {
        if (bitmap != null && pending.remove(handle)) {
          prepared[handle] = Entry(bitmap, holders = 1)
          result.success(true)
        } else {
          pending.remove(handle)
          bitmap?.recycle()
          result.success(false)
        }
      }
    }
  }

  private fun release(handle: String) {
    if (pending.remove(handle)) return
    prepared[handle]?.let { drop(handle, it) }
  }

  private fun drop(handle: String, entry: Entry) {
    entry.holders--
    if (entry.holders > 0) return
    if (prepared[handle] === entry) prepared.remove(handle)
    entry.bitmap.recycle()
  }

  @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
  private fun decodeWithGainmap(id: String?, path: String?): Bitmap? {
    val file = path?.let(::File) ?: id?.takeIf { it.startsWith(PRIVATE_PREFIX) }?.let { File(it.removePrefix(PRIVATE_PREFIX)) }
    val source = if (file != null) {
      if (file.extension.lowercase() !in GAINMAP_EXTENSIONS || !file.exists()) return null
      ImageDecoder.createSource(file)
    } else {
      val mediaId = id?.toLongOrNull() ?: return null
      val uri = ContentUris.withAppendedId(Images.Media.EXTERNAL_CONTENT_URI, mediaId)
      if (activity.contentResolver.getType(uri) !in GAINMAP_MIME_TYPES) return null
      ImageDecoder.createSource(activity.contentResolver, uri)
    }

    val bitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
      val width = info.size.width
      val height = info.size.height
      val scale = min(
        1.0,
        min(MAX_LONG_SIDE.toDouble() / max(width, height), sqrt(MAX_PIXELS / (width.toDouble() * height)))
      )
      if (scale < 1.0) {
        decoder.setTargetSize(max(1, (width * scale).roundToInt()), max(1, (height * scale).roundToInt()))
      }
    }
    if (bitmap.hasGainmap()) return bitmap
    bitmap.recycle()
    return null
  }

  private fun onViewAttached() {
    attachedViews++
    if (attachedViews == 1) {
      colorModeBeforeHdr = activity.window.colorMode
      activity.window.colorMode = ActivityInfo.COLOR_MODE_HDR
    }
  }

  private fun onViewDetached() {
    attachedViews--
    if (attachedViews == 0) {
      activity.window.colorMode = colorModeBeforeHdr
    }
  }

  private inner class HdrImageView(context: Context, bitmap: Bitmap?, private val onDispose: () -> Unit) :
    PlatformView, View.OnAttachStateChangeListener {
    private val imageView = ImageView(context).apply {
      scaleType = ImageView.ScaleType.FIT_CENTER
      importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
      isClickable = false
      isFocusable = false
      setImageBitmap(bitmap)
      addOnAttachStateChangeListener(this@HdrImageView)
    }
    private var attached = false
    private var disposed = false

    override fun getView(): View = imageView

    override fun onViewAttachedToWindow(view: View) {
      if (attached || disposed) return
      attached = true
      onViewAttached()
    }

    override fun onViewDetachedFromWindow(view: View) {
      if (!attached) return
      attached = false
      onViewDetached()
    }

    override fun dispose() {
      if (disposed) return
      disposed = true
      imageView.removeOnAttachStateChangeListener(this)
      onViewDetachedFromWindow(imageView)
      imageView.setImageDrawable(null)
      onDispose()
    }
  }
}
