package dev.amphora.core

import dev.amphora.model.UploadJob

/**
 * State-machine I9: state changes pass straight through, byte progress is held to one event per job
 * per [intervalMillis], and [flush] delivers whatever was held back.
 *
 * The transport reports every buffer it writes. Forwarding those would cross the React Native bridge
 * thousands of times a second for a number nobody can read that fast.
 */
class CoalescingEmitter(
    private val delegate: EventEmitter,
    private val now: () -> Long = System::currentTimeMillis,
    private val intervalMillis: Long = 1_000,
) : EventEmitter {
    private class Held(val bytesTransferred: Long, val total: Long)

    private val lastSentAt = HashMap<String, Long>()
    private val held = HashMap<String, Held>()

    @Synchronized
    override fun progress(jobId: String, bytesTransferred: Long, total: Long) {
        val at = now()
        val last = lastSentAt[jobId]
        if (last != null && at - last < intervalMillis) {
            held[jobId] = Held(bytesTransferred, total)
            return
        }
        lastSentAt[jobId] = at
        held.remove(jobId)
        delegate.progress(jobId, bytesTransferred, total)
    }

    /** Held progress goes first, so a host never sees bytes move after the state that ended them. */
    @Synchronized
    override fun stateChanged(job: UploadJob) {
        deliverHeld(job.id)
        delegate.stateChanged(job)
        if (job.isTerminal) lastSentAt.remove(job.id)
    }

    @Synchronized
    override fun flush(jobId: String) {
        deliverHeld(jobId)
        delegate.flush(jobId)
    }

    private fun deliverHeld(jobId: String) {
        held.remove(jobId)?.let { delegate.progress(jobId, it.bytesTransferred, it.total) }
    }
}
