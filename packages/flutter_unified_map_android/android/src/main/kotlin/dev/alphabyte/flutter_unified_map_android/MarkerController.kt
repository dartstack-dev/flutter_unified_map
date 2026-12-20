package dev.alphabyte.flutter_unified_map_android

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Trace
import android.util.Log
import android.view.Choreographer
import android.view.animation.AnimationUtils
import android.view.animation.PathInterpolator
import com.google.android.gms.maps.GoogleMap
import com.google.android.gms.maps.Projection
import com.google.android.gms.maps.model.BitmapDescriptor
import com.google.android.gms.maps.model.BitmapDescriptorFactory
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.maps.model.Marker
import com.google.android.gms.maps.model.MarkerOptions

class MarkerController(private val map: GoogleMap, private val density: Density) {
    private val bitmaps = HashMap<String, Bitmap>()
    private val descriptors = HashMap<String, BitmapDescriptor>()
    private val tappable = HashSet<String>()
    private val missingLogged = HashSet<String>()

    /** Stands in for a missing icon: without one, Google draws its default red pin. */
    private val blank: BitmapDescriptor by lazy {
        BitmapDescriptorFactory.fromBitmap(Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888))
    }

    private val transitions = MarkerTransitions<GoogleMarker>(AnimatorClock, TimeBudget(FLIGHTS_FRAME_BUDGET_NANOS))

    fun registerIcons(icons: List<PIcon>) {
        Trace.beginSection("UnifiedMaps.registerIcons")
        try {
            decodeIcons(icons)
        } finally {
            Trace.endSection()
        }
    }

    private fun decodeIcons(icons: List<PIcon>) {
        for (icon in icons) {
            val decoded = BitmapFactory.decodeByteArray(icon.pngBytes, 0, icon.pngBytes.size)
            if (decoded == null) {
                Log.w(TAG, "icon ${icon.key}: the PNG cannot be decoded")
                continue
            }
            val width = density.pxInt(icon.logicalSize.width).coerceAtLeast(1)
            val height = density.pxInt(icon.logicalSize.height).coerceAtLeast(1)
            bitmaps[icon.key] = if (decoded.width == width && decoded.height == height) decoded
            else Bitmap.createScaledBitmap(decoded, width, height, true)
            descriptors.remove(icon.key)
            missingLogged.remove(icon.key)
        }
    }

    /**
     * Icons are kept until Dart drops them, which it does for icons no marker references: a marker already placed
     * keeps the image it was given.
     */
    fun unregisterIcons(keys: List<String>) {
        for (key in keys) {
            bitmaps.remove(key)
            descriptors.remove(key)
        }
    }

    fun update(added: List<PMarker>, changed: List<PMarker>, removedIds: List<String>, transition: PMarkerTransition?) {
        Trace.beginSection("UnifiedMaps.updateMarkers")
        try {
            applyUpdate(added, changed, removedIds, transition)
        } finally {
            Trace.endSection()
        }
    }

    private fun applyUpdate(added: List<PMarker>, changed: List<PMarker>, removedIds: List<String>, transition: PMarkerTransition?) {
        for (id in removedIds) tappable.remove(id)
        val placed = changed + added
        transitions.update(
            removedIds,
            placed.map { Placement(it.id, it.position.toFrame(it.opacity?.toFloat() ?: 1f), it) },
            transition?.let { pigeon ->
                MarkerTransition(
                    pigeon.durationMillis,
                    pigeon.appearFrom.mapValues { it.value.toFrame() },
                    pigeon.disappearTo.mapValues { it.value.toFrame() },
                )
            },
            create = { marker, frame, flying -> add(marker, frame, flying) },
            reuse = { marker, native -> apply(native, marker) },
        )
    }

    fun isTappable(id: String): Boolean = id in tappable

    /**
     * The tappable live marker drawn under [x], [y] (view pixels), topmost first. MapKit lets a tap through a
     * disappearing marker to the marker under it, while Google Maps gives the tap to the topmost marker, disappearing
     * or not: the map view asks here instead. Lowering each disappearing marker would cost a zIndex change, which
     * Google Maps pays with a re-sort of its markers, about 1 ms per marker on a low-end phone.
     */
    fun tappableAt(projection: Projection, x: Float, y: Float): String? {
        var found: String? = null
        var foundZ = Float.NEGATIVE_INFINITY
        for ((id, handle) in transitions.liveMarkers) {
            if (id !in tappable || !handle.isOnMap) continue
            val bitmap = handle.iconKey?.let(bitmaps::get) ?: continue
            val look = handle.look
            if (look.zIndex < foundZ) continue
            val frame = handle.frame
            val point = projection.toScreenLocation(LatLng(frame.latitude, frame.longitude))
            val left = point.x - look.anchorX * bitmap.width
            val top = point.y - look.anchorY * bitmap.height
            if (x >= left && x < left + bitmap.width && y >= top && y < top + bitmap.height) {
                found = id
                foundZ = look.zIndex
            }
        }
        return found
    }

    /** Compares the [Marker]s: Google Maps hands listeners a new wrapper for the same marker. */
    fun isDisappearing(marker: Marker): Boolean {
        val id = marker.tag as? String ?: return false
        return transitions.disappearing(id)?.isShowing(marker) == true
    }

    /** See [MarkerTransitions.beginSnapshot]. */
    fun beginSnapshot(): Boolean = transitions.beginSnapshot()

    fun endSnapshot() = transitions.endSnapshot()

    /** Forgets every marker without removing it from the map, which is being destroyed. */
    fun clear() {
        transitions.clear()
        tappable.clear()
        descriptors.clear()
        bitmaps.clear()
    }

    /** A marker about to fly in is created when it first shows: see [GoogleMarker]. */
    private fun add(marker: PMarker, frame: MarkerFrame, flying: Boolean): GoogleMarker? {
        val descriptor = descriptor(marker.iconKey)
        val handle = GoogleMarker(map, marker.id, frame, marker.look(), marker.iconKey.takeIf { descriptor != null }, descriptor ?: blank)
        if (!flying && !handle.show()) return null
        if (marker.tappable) tappable.add(marker.id) else tappable.remove(marker.id)
        return handle
    }

    private fun apply(native: GoogleMarker, marker: PMarker) {
        if (native.iconKey != marker.iconKey) {
            val descriptor = descriptor(marker.iconKey)
            native.setIcon(marker.iconKey.takeIf { descriptor != null }, descriptor ?: blank)
        }
        native.restyle(marker.look())
        if (marker.tappable) tappable.add(marker.id) else tappable.remove(marker.id)
    }

    private fun descriptor(key: String): BitmapDescriptor? {
        descriptors[key]?.let { return it }
        val bitmap = bitmaps[key]
        if (bitmap == null) {
            if (missingLogged.add(key)) Log.w(TAG, "icon $key was never registered or could not be decoded")
            return null
        }
        return BitmapDescriptorFactory.fromBitmap(bitmap).also { descriptors[key] = it }
    }
}

private data class MarkerLook(val anchorX: Float, val anchorY: Float, val zIndex: Float, val flat: Boolean, val rotation: Float)

private fun PMarker.look() = MarkerLook(anchor.x.toFloat(), anchor.y.toFloat(), zIndex.toFloat(), flat, rotation.toFloat())

/**
 * One marker, added to Google Maps when it first shows: a marker flying in starts fully transparent, so it is created
 * among the flight moves, under the frame budget, rather than in the update that brought it, where a big batch would
 * block the main thread (about 0.4 ms per marker on a low-end phone). Keeps the frame, icon and look it last set, so
 * that transitions do not read them back through the Maps SDK, and writes only what changed.
 */
private class GoogleMarker(
    private val map: GoogleMap,
    private val id: String,
    private var cached: MarkerFrame,
    look: MarkerLook,
    iconKey: String?,
    private var icon: BitmapDescriptor,
) : MarkerHandle {
    private var marker: Marker? = null
    private var visible = true

    var look: MarkerLook = look
        private set

    /** The icon shown, null for the blank stand-in of a missing icon. */
    var iconKey: String? = iconKey
        private set

    val isOnMap: Boolean get() = marker != null

    fun isShowing(other: Marker): Boolean = marker == other

    /** Adds the marker to the map unless it is there already; false when Google Maps refused it. */
    fun show(): Boolean {
        if (marker != null) return true
        val position = LatLng(cached.latitude, cached.longitude)
        val options = MarkerOptions()
            .position(position)
            .alpha(cached.alpha)
            .anchor(look.anchorX, look.anchorY)
            .zIndex(look.zIndex)
            .flat(look.flat)
            .rotation(look.rotation)
            .visible(visible)
            .icon(icon)
        val added = map.addMarker(options) ?: return false
        added.tag = id
        marker = added
        return true
    }

    override var frame: MarkerFrame
        get() = cached
        set(value) {
            val position = LatLng(value.latitude, value.longitude)
            val old = cached
            cached = MarkerFrame(position.latitude, position.longitude, value.alpha)
            val native = marker
            if (native == null) {
                if (value.alpha > 0f) show()
                return
            }
            if (old.latitude != position.latitude || old.longitude != position.longitude) {
                native.position = position
            }
            if (old.alpha != value.alpha) native.alpha = value.alpha
        }

    fun setIcon(key: String?, descriptor: BitmapDescriptor) {
        iconKey = key
        icon = descriptor
        val native = marker ?: return
        native.setIcon(descriptor)
    }

    fun restyle(look: MarkerLook) {
        val old = this.look
        if (look == old) return
        this.look = look
        val native = marker ?: return
        if (old.anchorX != look.anchorX || old.anchorY != look.anchorY) native.setAnchor(look.anchorX, look.anchorY)
        if (old.zIndex != look.zIndex) native.zIndex = look.zIndex
        if (old.flat != look.flat) native.isFlat = look.flat
        if (old.rotation != look.rotation) native.rotation = look.rotation
    }

    override var isVisible: Boolean
        get() = visible
        set(value) {
            if (value == visible) return
            visible = value
            val native = marker ?: return
            native.isVisible = value
        }

    override fun remove() {
        val native = marker ?: return
        marker = null
        native.remove()
    }
}

/** About half a 60 Hz frame, so that the map and Flutter keep the rest. */
private const val FLIGHTS_FRAME_BUDGET_NANOS = 4_000_000L

/**
 * Shared by the transitions of one map, which a frame plays one after another: the frame is told apart by the
 * animation clock, which Choreographer locks for the whole frame.
 */
private class TimeBudget(private val nanos: Long) : FrameBudget {
    private var frame = Long.MIN_VALUE
    private var frameStarted = 0L

    override fun hasTime(): Boolean {
        val now = System.nanoTime()
        val current = AnimationUtils.currentAnimationTimeMillis()
        if (current != frame) {
            frame = current
            frameStarted = now
        }
        return now - frameStarted < nanos
    }
}

/**
 * cubic-bezier(0.42, 0, 0.58, 1): the ease-in-out of MapKit's backend and of Flutter's Curves.easeInOut. Flights that
 * the frame budget left behind at the end land in the next frames.
 */
private object AnimatorClock : TransitionClock {
    override fun play(durationMillis: Long, onFrame: (Float) -> Boolean, onEnd: () -> Unit): Playback {
        val animator = ValueAnimator.ofFloat(0f, 1f)
        var cancelled = false
        var landing: Choreographer.FrameCallback? = null
        var more = false
        animator.duration = durationMillis
        animator.interpolator = PathInterpolator(0.42f, 0f, 0.58f, 1f)
        animator.addUpdateListener { more = onFrame(it.animatedValue as Float) }
        animator.addListener(
            object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    if (cancelled || !more) return onEnd()
                    landing = object : Choreographer.FrameCallback {
                        override fun doFrame(frameTimeNanos: Long) {
                            if (onFrame(1f)) {
                                Choreographer.getInstance().postFrameCallback(this)
                            } else {
                                landing = null
                                onEnd()
                            }
                        }
                    }.also { Choreographer.getInstance().postFrameCallback(it) }
                }
            },
        )
        animator.start()
        return Playback {
            cancelled = true
            val waiting = landing
            if (waiting == null) {
                animator.cancel()
            } else {
                landing = null
                Choreographer.getInstance().removeFrameCallback(waiting)
                onEnd()
            }
        }
    }
}

private fun PLatLng.toFrame(alpha: Float = 1f) = MarkerFrame(latitude, longitude, alpha.coerceIn(0f, 1f))
