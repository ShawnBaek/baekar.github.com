package com.baekar.demo

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.Paint
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.media.Image
import android.media.ImageReader
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.view.View
import com.baekar.engine.BaekAR
import com.baekar.engine.CameraIntrinsics
import com.baekar.engine.Marker
import com.baekar.engine.MotionTracker
import com.baekar.engine.TrackedMarker

/** Shows the back camera with the outline and axes of the marker (assets/marker.png). */
class MainActivity : Activity() {
    private lateinit var view: FrameView
    private var thread: HandlerThread? = null
    private var device: CameraDevice? = null
    private var reader: ImageReader? = null
    private var motion: MotionTracker? = null
    /** Nanoseconds, of the last finished picture; they change slowly. Used on the camera thread. */
    private var exposure = 0L
    private var readout = 0L

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        view = FrameView(this)
        setContentView(view)
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED)
            requestPermissions(arrayOf(Manifest.permission.CAMERA), 1)
    }

    override fun onResume() {
        super.onResume()
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) startCamera()
        else view.message = "BaekAR needs the camera"
    }

    override fun onPause() {
        device?.close()
        device = null
        thread?.quitSafely()
        thread?.join()
        thread = null
        reader?.close()
        reader = null
        motion?.close()
        motion = null
        super.onPause()
    }

    @SuppressLint("MissingPermission")  // checked in onResume
    private fun startCamera() {
        if (thread != null) return
        val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val id = manager.cameraIdList.firstOrNull {
            manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK
        } ?: manager.cameraIdList.firstOrNull()
        if (id == null) {
            view.message = "This device has no camera"
            return
        }
        val characteristics = manager.getCameraCharacteristics(id)
        view.rotation = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
        val camera = intrinsics(characteristics)
        val motion = MotionTracker(this, view.rotation)
        this.motion = motion
        // Sensors count time since boot. Some cameras use a clock that stops in sleep.
        val sameClock = characteristics.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE) ==
            CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME
        val image = assets.open("marker.png").use { BitmapFactory.decodeStream(it) }

        val thread = HandlerThread("camera").also { it.start() }
        this.thread = thread
        val handler = Handler(thread.looper)
        val engine = BaekAR(listOf(Marker("marker", image)))
        val reader = ImageReader.newInstance(WIDTH, HEIGHT, ImageFormat.YUV_420_888, 2)
        this.reader = reader
        // Frame and result are shown together, so the outline never lags behind.
        reader.setOnImageAvailableListener({ r ->
            r.acquireLatestImage()?.use { frame ->
                val y = frame.planes[0]
                // The timestamp is when the first row starts; the motion is that of the middle row.
                val start = frame.timestamp + if (sameClock) 0 else SystemClock.elapsedRealtimeNanos() - System.nanoTime()
                val found = engine.process(y.buffer, frame.width, frame.height, y.rowStride, camera,
                                           motion.at(start + (exposure + readout) / 2, exposure))
                val picture = bitmap(frame)
                runOnUiThread { view.show(picture, found, camera) }
            }
        }, handler)
        manager.openCamera(id, object : CameraDevice.StateCallback() {
            override fun onOpened(opened: CameraDevice) {
                device = opened
                @Suppress("DEPRECATION")  // the replacement needs API 28
                opened.createCaptureSession(listOf(reader.surface), object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        val request = opened.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                        request.addTarget(reader.surface)
                        request.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                        session.setRepeatingRequest(request.build(), object : CameraCaptureSession.CaptureCallback() {
                            override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult) {
                                exposure = result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: 0
                                readout = result.get(CaptureResult.SENSOR_ROLLING_SHUTTER_SKEW) ?: 0
                            }
                        }, handler)
                    }
                    override fun onConfigureFailed(session: CameraCaptureSession) { fail("The camera refused 640 x 480") }
                }, handler)
            }
            override fun onClosed(camera: CameraDevice) { engine.close() }
            override fun onDisconnected(camera: CameraDevice) { camera.close() }
            override fun onError(camera: CameraDevice, error: Int) {
                camera.close()
                fail("Camera error $error")
            }
        }, handler)
    }

    private fun fail(text: String) = runOnUiThread { view.message = text }

    private fun intrinsics(c: CameraCharacteristics): CameraIntrinsics {
        val focal = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull()
        val sensor = c.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
        if (focal == null || sensor == null || sensor.width <= 0 || focal <= 0) return CameraIntrinsics.typical(WIDTH, HEIGHT)
        val f = focal / sensor.width.toDouble() * WIDTH
        return CameraIntrinsics(f, f, (WIDTH - 1) / 2.0, (HEIGHT - 1) / 2.0)
    }

    private fun bitmap(image: Image): Bitmap {
        val (y, u, v) = image.planes
        val w = image.width
        val pixels = IntArray(w * image.height)
        for (row in 0 until image.height) for (x in 0 until w) {
            val l = y.buffer.get(row * y.rowStride + x).toInt() and 255
            val c = row / 2 * u.rowStride + x / 2 * u.pixelStride
            val cb = (u.buffer.get(c).toInt() and 255) - 128
            val cr = (v.buffer.get(c).toInt() and 255) - 128
            val r = (l + (359 * cr shr 8)).coerceIn(0, 255)
            val g = (l - (88 * cb + 183 * cr shr 8)).coerceIn(0, 255)
            val b = (l + (454 * cb shr 8)).coerceIn(0, 255)
            pixels[row * w + x] = Color.rgb(r, g, b)
        }
        return Bitmap.createBitmap(pixels, w, image.height, Bitmap.Config.ARGB_8888)
    }

    private companion object {
        const val WIDTH = 640
        const val HEIGHT = 480
    }
}

/** Draws a frame, turned upright, with the markers found in it. */
private class FrameView(context: Context) : View(context) {
    /** Degrees the sensor image must be turned clockwise. */
    var rotation = 90
    var message: String? = null
        set(value) { field = value; invalidate() }
    private var frame: Bitmap? = null
    private var markers = emptyList<TrackedMarker>()
    private var camera: CameraIntrinsics? = null
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeWidth = 3f }
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; textSize = 42f; textAlign = Paint.Align.CENTER }

    fun show(frame: Bitmap, markers: List<TrackedMarker>, camera: CameraIntrinsics) {
        this.frame = frame
        this.markers = markers
        this.camera = camera
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(Color.BLACK)
        message?.let { canvas.drawText(it, width / 2f, height / 2f, text) }
        val frame = frame ?: return
        val camera = camera ?: return
        val turned = rotation % 180 != 0
        val w = if (turned) frame.height else frame.width
        val h = if (turned) frame.width else frame.height
        val scale = minOf(width.toFloat() / w, height.toFloat() / h)
        canvas.concat(Matrix().apply {
            postTranslate(-frame.width / 2f, -frame.height / 2f)
            postRotate(rotation.toFloat())
            postScale(scale, scale)
            postTranslate(width / 2f, height / 2f)
        })
        canvas.drawBitmap(frame, 0f, 0f, null)
        canvas.translate(0.5f, 0.5f)  // pixel centres
        for (marker in markers) {
            val c = marker.corners
            line.color = if (marker.isPredicted) Color.GRAY else Color.rgb(0, 229, 160)
            for (i in 0..3) canvas.drawLine(c[2 * i], c[2 * i + 1], c[(2 * i + 2) % 8], c[(2 * i + 3) % 8], line)
            val p = marker.pose
            fun pixel(x: Float, y: Float, z: Float): FloatArray {
                val v = FloatArray(3) { p[4 * it] * x + p[4 * it + 1] * y + p[4 * it + 2] * z + p[4 * it + 3] }
                return floatArrayOf((camera.fx * v[0] / v[2] + camera.cx).toFloat(), (camera.fy * v[1] / v[2] + camera.cy).toFloat())
            }
            val o = pixel(0f, 0f, 0f)
            for ((tip, color) in listOf(pixel(0.3f, 0f, 0f) to Color.RED, pixel(0f, 0.3f, 0f) to Color.GREEN,
                                        pixel(0f, 0f, -0.3f) to Color.BLUE)) {
                line.color = color
                canvas.drawLine(o[0], o[1], tip[0], tip[1], line)
            }
        }
    }
}
