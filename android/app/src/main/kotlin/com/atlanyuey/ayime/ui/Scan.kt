package com.atlanyuey.ayime.ui

import androidx.camera.compose.CameraXViewfinder
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.SurfaceRequest
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.lifecycle.awaitInstance
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.atlanyuey.ayime.R
import com.atlanyuey.ayime.sync.PairingLink
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.util.concurrent.Executors
import kotlinx.coroutines.awaitCancellation

/** Reads QR codes, on the phone alone. */
private class Reader(private val found: (String) -> Unit) : ImageAnalysis.Analyzer {
    private val reader = QRCodeReader()
    private val hints = mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE), DecodeHintType.TRY_HARDER to true, DecodeHintType.CHARACTER_SET to "UTF-8")

    override fun analyze(image: ImageProxy) = image.use {
        val plane = it.planes[0]   // brightness
        val bytes = ByteArray(plane.buffer.remaining()).also(plane.buffer::get)
        val source = PlanarYUVLuminanceSource(bytes, plane.rowStride, it.height, 0, 0, it.width, it.height, false)
        try {
            found(reader.decode(BinaryBitmap(HybridBinarizer(source)), hints).text)
        } catch (_: ReaderException) {
        } finally {
            reader.reset()
        }
    }
}

@Composable
fun ScanPage(back: () -> Unit) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    var request by remember { mutableStateOf<SurfaceRequest?>(null) }
    var said by remember { mutableStateOf("对准另一台设备上的二维码") }
    LaunchedEffect(owner) {
        val queue = Executors.newSingleThreadExecutor()
        val cameras = try { ProcessCameraProvider.awaitInstance(context) } catch (_: Exception) { said = "打不开相机"; return@LaunchedEffect }
        val main = ContextCompat.getMainExecutor(context)
        var done = false
        val analysis = ImageAnalysis.Builder().setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build()
        analysis.setAnalyzer(queue, Reader { text ->
            main.execute {
                if (done) return@execute
                val link = PairingLink.parse(text)
                if (link == null) said = "这不是月影输入法的二维码"
                else {
                    done = true
                    back()
                    Desk.offer(link)
                }
            }
        })
        val preview = Preview.Builder().build().apply { setSurfaceProvider { request = it } }
        try {
            val camera = if (cameras.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA)) CameraSelector.DEFAULT_BACK_CAMERA else CameraSelector.DEFAULT_FRONT_CAMERA
            cameras.bindToLifecycle(owner, camera, preview, analysis)
            awaitCancellation()
        } catch (_: IllegalArgumentException) {
            said = "这台设备没有能用的相机"
        } finally {
            cameras.unbind(preview, analysis)
            queue.shutdown()
        }
    }
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        request?.let { CameraXViewfinder(it, Modifier.fillMaxSize()) }
        Box(Modifier.align(Alignment.Center).widthIn(max = 320.dp).fillMaxWidth(0.72f).aspectRatio(1f).border(3.dp, Color.White, RoundedCornerShape(32.dp)))
        Text(
            said, Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(32.dp).clip(CircleShape).background(Color(0xB3000000)).padding(20.dp, 12.dp),
            Color.White, style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center,
        )
        FilledTonalIconButton(back, Modifier.statusBarsPadding().padding(12.dp)) { Sign(R.drawable.ic_close, "关闭") }
    }
}
