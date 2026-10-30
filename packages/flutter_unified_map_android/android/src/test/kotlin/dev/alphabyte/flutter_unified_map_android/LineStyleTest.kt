package dev.alphabyte.flutter_unified_map_android

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class LineStyleTest {
    private val density = Density { 2f }

    private fun polyline(dashPattern: List<Double>? = null, widthInMeters: Boolean? = null, latitude: Double = 0.0) =
        PPolyline(
        id = "l",
        points = listOf(PLatLng(latitude = latitude, longitude = 0.0)),
        colorArgb = 0xFF0000FF,
        width = 5.0,
        borderColorArgb = 0xFFFFFFFF,
        borderWidth = 3.0,
        dashPattern = dashPattern,
        cap = PStrokeCap.ROUND,
        join = PStrokeJoin.ROUND,
        zIndex = 2.0,
        geodesic = false,
        widthInMeters = widthInMeters,
    )

    @Test
    fun theBorderIsWiderAndBeneath() {
        assertEquals(10f, LineStyle.width(polyline(), border = false, density))
        assertEquals(16f, LineStyle.width(polyline(), border = true, density))
        assertEquals(2f, LineStyle.zIndex(polyline(), border = false))
        assertEquals(1.5f, LineStyle.zIndex(polyline(), border = true))
        assertEquals(0xFFFFFFFF, LineStyle.color(polyline(), border = true))
        assertEquals(0xFF0000FF, LineStyle.color(polyline(), border = false))
    }

    @Test
    fun dashesAreInPhysicalPixelsAndPaired() {
        assertNull(LineStyle.dashes(null, density))
        assertNull(LineStyle.dashes(emptyList(), density))
        assertEquals(listOf(24f, 16f), LineStyle.dashes(listOf(12.0, 8.0), density))
        assertEquals(listOf(10f, 4f, 2f, 10f, 4f, 2f), LineStyle.dashes(listOf(5.0, 2.0, 1.0), density))
    }

    @Test
    fun aGroundWidthFollowsTheZoom() {
        val meters = polyline(widthInMeters = true)
        // 5 m at the equator, zoom 20: 156543.03392 / 2^20 m per logical pixel, doubled by the density.
        val metersPerPixel = 156543.03392 / 1048576.0
        assertEquals((5.0 / metersPerPixel * 2).toFloat(), LineStyle.width(meters, border = false, density, 20f))
        assertEquals((8.0 / metersPerPixel * 2).toFloat(), LineStyle.width(meters, border = true, density, 20f))
        assertEquals(
            LineStyle.width(meters, border = false, density, 20f) / 2,
            LineStyle.width(meters, border = false, density, 19f),
            0.01f,
        )
        assertEquals(10f, LineStyle.width(meters, border = false, density), "no camera yet: drawn as pixels")
    }

    @Test
    fun densityIsReadOnEachUse() {
        var scale = 2f
        val live = Density { scale }
        assertEquals(10f, LineStyle.width(polyline(), border = false, live))
        scale = 3f
        assertEquals(15f, LineStyle.width(polyline(), border = false, live))
    }
}
