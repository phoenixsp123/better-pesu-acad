package com.betterpesu.better_pesu_acad

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.speech.RecognizerIntent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val channelName = "com.betterpesu/pdf"
    private val speechChannelName = "com.betterpesu/speech"
    private val speechReqCode = 4901
    private val executor = Executors.newSingleThreadExecutor()
    private var pendingSpeechResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPageCount" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.error("INVALID_ARGS", "Missing path", null)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            try {
                                val file = File(path)
                                val pfd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                                val renderer = PdfRenderer(pfd)
                                val count = renderer.pageCount
                                renderer.close()
                                pfd.close()
                                runOnUiThread { result.success(count) }
                            } catch (e: Exception) {
                                runOnUiThread { result.success(0) }
                            }
                        }
                    }

                    "renderPage" -> {
                        val path = call.argument<String>("path")
                        val pageIndex = call.argument<Int>("pageIndex")
                        val width = call.argument<Number>("width")?.toInt() ?: 1200
                        if (path == null || pageIndex == null) {
                            result.error("INVALID_ARGS", "Missing args", null)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            try {
                                val file = File(path)
                                val pfd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                                val renderer = PdfRenderer(pfd)
                                if (pageIndex < 0 || pageIndex >= renderer.pageCount) {
                                    renderer.close()
                                    pfd.close()
                                    runOnUiThread { result.success(null) }
                                    return@execute
                                }
                                val page = renderer.openPage(pageIndex)
                                val aspect = page.height.toFloat() / Math.max(1, page.width).toFloat()
                                val outW = Math.max(100, width)
                                val outH = Math.max(100, (outW * aspect).toInt())
                                val bitmap = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
                                val canvas = Canvas(bitmap)
                                canvas.drawColor(Color.WHITE)
                                page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                page.close()
                                renderer.close()
                                pfd.close()

                                val baos = ByteArrayOutputStream()
                                bitmap.compress(Bitmap.CompressFormat.PNG, 95, baos)
                                bitmap.recycle()
                                val bytes = baos.toByteArray()
                                runOnUiThread { result.success(bytes) }
                            } catch (e: Exception) {
                                runOnUiThread { result.success(null) }
                            }
                        }
                    }

                    "extractText" -> {
                        // Dart falls back to Syncfusion PDF text extractor on Android
                        result.success(null)
                    }

                    "shareFile" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        try {
                            val file = File(path)
                            val uri = androidx.core.content.FileProvider.getUriForFile(
                                this,
                                "${packageName}.fileprovider",
                                file
                            )
                            val mime = if (file.name.endsWith(".csv", ignoreCase = true)) "text/csv" else "application/pdf"
                            val intent = Intent(Intent.ACTION_SEND).apply {
                                type = mime
                                putExtra(Intent.EXTRA_STREAM, uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            startActivity(Intent.createChooser(intent, "Share File"))
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, speechChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listenOnce", "startListening" -> {
                        if (pendingSpeechResult != null) {
                            result.error("BUSY", "Speech recognition already active.", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                                putExtra(RecognizerIntent.EXTRA_PROMPT, "Speak your question…")
                            }
                            pendingSpeechResult = result
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, speechReqCode)
                        } catch (e: Exception) {
                            pendingSpeechResult = null
                            result.error("UNAVAILABLE", "Speech recognizer unavailable on this device.", null)
                        }
                    }
                    "stopListening", "cancelListening" -> {
                        pendingSpeechResult = null
                        result.success("")
                    }
                    else -> result.notImplemented()
                }
            }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == speechReqCode) {
            val cb = pendingSpeechResult
            pendingSpeechResult = null
            if (cb != null) {
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                    cb.success(matches?.firstOrNull() ?: "")
                } else {
                    cb.success("")
                }
            }
        }
    }
}
