package com.hermesagent.hermes_android

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.speech.SpeechRecognizer

/** Main-looper admission + one joinable native speech owner. Construction is inert. */
internal class VoiceInputEngine(
    private val context: Context,
    private val eventSink: (Map<String, Any?>) -> Unit,
    private val main: VoiceScheduler = AndroidVoiceScheduler(),
    private val recognizerFactory: (Context) -> SpeechRecognizer = SpeechRecognizer::createSpeechRecognizer,
    private val permissionGranted: () -> Boolean = {
        context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    },
    private val sttAvailable: () -> Boolean = { SpeechRecognizer.isRecognitionAvailable(context) },
) {
    private class Session(val key: VoiceSessionKey) {
        var seq = 0L
        var revoked = false
        var stopped = false
        val usedOperations = mutableSetOf<String>()
    }

    private class Capture(val session: Session, val operationId: String, var start: VoiceCompletion?) {
        val key get() = session.key
        var revoked = false
        var speech: JoinableSpeechRecognizer? = null
        val waiters = mutableListOf<VoiceCompletion>()
        var stopReason: String? = null
    }

    private val sessions = mutableMapOf<VoiceSessionKey, Session>()
    private val latestGeneration = mutableMapOf<String, Long>()
    private val revokedThrough = mutableMapOf<String, Long>()
    private var capture: Capture? = null
    private var foreground = false
    private var closed = false
    internal val audioOwner: String get() = if (capture != null) "speech" else "none"

    fun setForeground(visible: Boolean) {
        main.requireMainThread()
        foreground = visible && !closed
        if (!foreground) revokeAll("background")
    }

    fun close() {
        main.requireMainThread()
        if (closed) return
        closed = true
        foreground = false
        revokeAll("nativeDetached")
    }

    private fun revokeAll(reason: String) {
        sessions.values.filter { !it.revoked }.map { it.key }.forEach { stop(it, reason) {} }
    }

    fun recognizeOnce(request: VoiceRecognitionRequest, completion: VoiceCompletion) {
        main.requireMainThread()
        val owned = claim(request.key, request.requestId, completion) ?: return
        owned.speech = JoinableSpeechRecognizer(
            context, request, main,
            event = { type, payload ->
                if (eligible(owned)) emit(owned.session, owned.operationId, type, payload)
            },
            ended = { outcome -> speechEnded(owned, outcome) },
            factory = recognizerFactory,
        )
        owned.speech!!.start()
        if (capture === owned) acknowledgeStart(owned, null)
    }

    private fun claim(key: VoiceSessionKey, operationId: String, completion: VoiceCompletion): Capture? {
        val failure = when {
            closed || !foreground -> VoiceFailure("notForeground", "Voice capture requires the visible app.")
            isStale(key) -> staleFailure()
            !permissionGranted() -> VoiceFailure("permissionDenied", "Microphone permission is required.")
            capture != null -> VoiceFailure("audioBusy", "Another voice operation is still releasing the microphone.")
            !sttAvailable() -> VoiceFailure("recognizerUnavailable", "Android speech recognition is unavailable.")
            else -> null
        }
        if (failure != null) { completion(failure); return null }
        val session = sessions.getOrPut(key) { Session(key) }
        if (!session.usedOperations.add(operationId)) {
            completion(staleFailure())
            return null
        }
        val owned = Capture(session, operationId, completion)
        if (!NativeVoiceLease.acquire(owned)) {
            completion(VoiceFailure("audioBusy", "Another native voice owner is still releasing the microphone."))
            return null
        }
        latestGeneration[key.ownerId] = key.generation
        capture = owned // Reserve before any asynchronous native start.
        return owned
    }

    fun finishRecognition(key: VoiceSessionKey, requestId: String, completion: VoiceCompletion) {
        main.requireMainThread()
        if (isStale(key)) { completion(staleFailure()); return }
        val owned = capture
        if (owned == null || owned.key != key || owned.operationId != requestId) {
            completion(null) // Already ended; never finish a replacement request.
            return
        }
        owned.waiters.add(completion)
        owned.speech!!.finish()
    }

    fun cancelRecognition(key: VoiceSessionKey, requestId: String, completion: VoiceCompletion) {
        main.requireMainThread()
        if (isStale(key)) { completion(staleFailure()); return }
        val owned = capture
        if (owned == null || owned.key != key || owned.operationId != requestId) {
            completion(null)
            return
        }
        owned.waiters.add(completion)
        owned.speech!!.cancel()
    }

    fun stop(key: VoiceSessionKey, reason: String, completion: VoiceCompletion) {
        main.requireMainThread()
        // This synchronous tombstone also rejects starts that have not reached the worker yet.
        revokedThrough[key.ownerId] = maxOf(revokedThrough[key.ownerId] ?: -1L, key.generation)
        val session = sessions.getOrPut(key) { Session(key) }
        session.revoked = true
        if (key.generation < (latestGeneration[key.ownerId] ?: -1L)) {
            completion(staleFailure())
            return // A late stop has no authority over a replacement generation.
        }
        val owned = capture
        if (owned == null || owned.key != key) {
            stopped(session, reason)
            completion(null)
            return
        }
        owned.revoked = true
        if (owned.stopReason == null) owned.stopReason = reason
        owned.waiters.add(completion)
        owned.speech?.cancel()
        // Speech completion is delivered only after destroy. No main-thread wait.
    }

    private fun speechEnded(owned: Capture, outcome: VoiceRecognitionOutcome) {
        main.requireMainThread()
        check(capture === owned)
        val deliver = eligible(owned)
        release(owned) // Adapter has already destroyed its recognizer on the main looper.
        acknowledgeStart(owned, if (deliver) outcome.failure else staleFailure())
        if (deliver) {
            emit(owned.session, owned.operationId, "recognitionEnded", mapOf(
                "reason" to outcome.reason, "hadNativeFinal" to outcome.hadNativeFinal,
            ))
            outcome.failure?.let { fail(owned, it) }
        }
        settle(owned)
    }

    private fun fail(owned: Capture, failure: VoiceFailure) {
        owned.session.revoked = true
        revokedThrough[owned.key.ownerId] = maxOf(revokedThrough[owned.key.ownerId] ?: -1L, owned.key.generation)
        emit(owned.session, owned.operationId, "error", mapOf("code" to failure.code, "message" to failure.message, "fatal" to true))
    }

    private fun release(owned: Capture) {
        capture = null
        NativeVoiceLease.release(owned)
    }

    private fun acknowledgeStart(owned: Capture, failure: VoiceFailure?) {
        val callback = owned.start
        owned.start = null
        callback?.invoke(failure)
    }

    private fun settle(owned: Capture) {
        owned.stopReason?.let { stopped(owned.session, it) }
        owned.waiters.toList().also { owned.waiters.clear() }.forEach { it(null) }
    }

    private fun stopped(session: Session, reason: String) {
        if (session.stopped) return
        session.stopped = true
        emit(session, "session", "stopped", mapOf("reason" to reason))
    }

    private fun eligible(owned: Capture): Boolean =
        capture === owned && !owned.revoked && !owned.session.revoked && foreground && !closed && !isStale(owned.key)

    private fun isStale(key: VoiceSessionKey): Boolean =
        key.generation <= (revokedThrough[key.ownerId] ?: -1L) ||
            key.generation < (latestGeneration[key.ownerId] ?: -1L) || sessions[key]?.revoked == true

    private fun staleFailure() = VoiceFailure("staleOwner", "This voice session has ended. Start a new session.")

    private fun emit(session: Session, operationId: String, type: String, payload: Map<String, Any?>) {
        eventSink(mapOf(
            "protocolVersion" to 1,
            "ownerId" to session.key.ownerId,
            "generation" to session.key.generation,
            "seq" to ++session.seq,
            "operationId" to operationId,
            "type" to type,
        ) + payload)
    }
}
