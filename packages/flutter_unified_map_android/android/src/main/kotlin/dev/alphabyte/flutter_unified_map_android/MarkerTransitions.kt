package dev.alphabyte.flutter_unified_map_android

/** A native marker as [MarkerTransitions] drives it. */
interface MarkerHandle {
    var frame: MarkerFrame
    var isVisible: Boolean

    fun remove()
}

/**
 * Plays one transition: [onFrame] gets the eased fraction, and once at 1 keeps getting 1 every frame while it returns
 * true; [onEnd] runs once, after that or on cancel.
 */
fun interface TransitionClock {
    fun play(durationMillis: Long, onFrame: (Float) -> Boolean, onEnd: () -> Unit): Playback
}

/**
 * Main-thread time the flights of a map's transitions may take in one frame. Each Maps SDK call costs a fraction of a
 * millisecond on a low-end phone, so a frame that moved every flight of a big batch would block the map for tens of
 * milliseconds; the flights left over move in the next frames.
 */
fun interface FrameBudget {
    /** Asked before each move but the first of a transition in a frame. */
    fun hasTime(): Boolean

    companion object {
        val UNLIMITED = FrameBudget { true }
    }
}

fun interface Playback {
    fun cancel()
}

class MarkerTransition(
    val durationMillis: Long,
    val appearFrom: Map<String, MarkerFrame> = emptyMap(),
    val disappearTo: Map<String, MarkerFrame> = emptyMap(),
)

/** [frame] is where the marker ends up, its alpha the marker's opacity. */
class Placement<T>(val id: String, val frame: MarkerFrame, val payload: T)

/**
 * The live markers of one map view and their transitions. Disappearing markers are not live: they stay in the
 * [FlightRegistry] until their batch ends.
 */
class MarkerTransitions<M : MarkerHandle>(
    private val clock: TransitionClock,
    private val budget: FrameBudget = FrameBudget.UNLIMITED,
) {
    private val live = LinkedHashMap<String, M>()
    private val flights = FlightRegistry<M>()
    private val playbacks = HashSet<Playback>()
    private var snapshots = 0

    internal operator fun get(id: String): M? = live[id]

    /** The live markers, oldest first. */
    internal val liveMarkers: Map<String, M> get() = live

    /**
     * Removes [removedIds], then places [targets] in order: [create] makes a missing marker at its start frame, told
     * whether a flight will move it from there, [reuse] updates the other properties of an existing one. Without
     * [transition], a marker is put at its target at once, unless it is already flying there.
     */
    fun <T> update(
        removedIds: List<String>,
        targets: List<Placement<T>>,
        transition: MarkerTransition?,
        create: (T, MarkerFrame, Boolean) -> M?,
        reuse: (T, M) -> Unit,
    ) {
        val animation = transition?.takeIf { it.durationMillis > 0 }
        val batch = FlightBatch<M>()
        for (id in removedIds) {
            val handle = live.remove(id) ?: continue
            val current = handle.frame
            flights.detach(id)
            if (animation == null) {
                handle.remove()
                continue
            }
            val (from, to) = MarkerPlans.disappear(current, animation.disappearTo[id])
            flights.add(batch, MarkerFlight(id, handle, from, to, removeAtEnd = true))
            if (snapshots > 0) handle.isVisible = false
        }
        for (placement in targets) {
            val id = placement.id
            val existing = live[id] ?: revive(id)
            if (existing == null) {
                if (animation == null) {
                    create(placement.payload, placement.frame, false)?.let { live[id] = it }
                    continue
                }
                val (from, to) = MarkerPlans.appear(placement.frame, animation.appearFrom[id])
                val handle = create(placement.payload, from, true) ?: continue
                live[id] = handle
                val flight = MarkerFlight(id, handle, from, to, removeAtEnd = false)
                flights.add(batch, flight)
                continue
            }
            val flight = flights[id]
            if (animation == null && flight != null && !flight.removeAtEnd && flight.to == placement.frame) {
                // Same target, other properties (an exact icon replacing a provisional one): the flight goes on.
                reuse(placement.payload, existing)
                continue
            }
            val current = existing.frame
            flights.detach(id)
            reuse(placement.payload, existing)
            val move = animation?.let { MarkerPlans.move(current, placement.frame) }
            if (move == null) {
                existing.frame = placement.frame
            } else {
                val flight = MarkerFlight(id, existing, move.first, move.second, removeAtEnd = false)
                flights.add(batch, flight)
                existing.frame = move.first
            }
        }
        if (animation != null && !batch.isEmpty) play(batch, animation.durationMillis)
    }

    private fun revive(id: String): M? {
        val flight = flights[id]?.takeIf { it.removeAtEnd } ?: return null
        flight.target.isVisible = true
        live[id] = flight.target
        return flight.target
    }

    private fun play(batch: FlightBatch<M>, durationMillis: Long) {
        var playback: Playback? = null
        var ended = false
        var cursor = 0
        val landed = HashSet<MarkerFlight<M>>()
        val started = clock.play(
            durationMillis,
            onFrame = { fraction ->
                // Round-robin, so that every flight moves even when the budget covers a part of them.
                val all = batch.all.toList()
                var visited = 0
                var moved = false
                while (visited < all.size && (!moved || budget.hasTime())) {
                    val flight = all[(cursor + visited) % all.size]
                    visited++
                    if (fraction < 1f) {
                        flight.target.frame = flight.frameAt(fraction)
                    } else if (landed.add(flight)) {
                        flight.target.frame = flight.to
                    } else {
                        continue
                    }
                    moved = true
                }
                if (all.isNotEmpty()) cursor = (cursor + visited) % all.size
                fraction >= 1f && all.any { it !in landed }
            },
            onEnd = {
                ended = true
                playback?.let(playbacks::remove)
                for (flight in flights.finish(batch)) {
                    if (flight.removeAtEnd) flight.target.remove() else flight.target.frame = flight.to
                }
            },
        )
        playback = started
        if (!ended) playbacks.add(started)
    }

    /** See [FlightRegistry.disappearing]. */
    fun disappearing(id: String): M? = flights.disappearing(id)

    /**
     * Hides disappearing markers until [endSnapshot] (the other in-flight markers keep their current opacity, as on
     * MapKit and flutter_map); returns whether that changed anything.
     */
    fun beginSnapshot(): Boolean {
        snapshots++
        var changed = false
        for (batch in flights.batches) {
            for (flight in batch.all) {
                if (!flight.removeAtEnd) continue
                if (flight.target.isVisible) changed = true
                flight.target.isVisible = false
            }
        }
        return changed
    }

    fun endSnapshot() {
        if (snapshots == 0 || --snapshots > 0) return
        for (batch in flights.batches) {
            for (flight in batch.all) if (flight.removeAtEnd) flight.target.isVisible = true
        }
    }

    /** Stops every transition and forgets every marker without touching it: the map that holds them is going away. */
    fun clear() {
        flights.clear()
        playbacks.toList().forEach { it.cancel() }
        playbacks.clear()
        snapshots = 0
        live.clear()
    }
}
