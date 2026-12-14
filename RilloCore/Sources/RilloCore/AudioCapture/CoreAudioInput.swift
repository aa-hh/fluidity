@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import FluidAudio
import Foundation
import os

private let log = Logger(subsystem: "com.rillo.app", category: "audio")

/// The real microphone: Core Audio's input unit (AUHAL) on the chosen input device, converted to 16 kHz mono
/// with FluidAudio's `AudioConverter`.
///
/// The unit is built and initialised ahead of time, by `prepare()` whenever the device to record from changes, but
/// started only for a recording. So the microphone is in use only while recording, and a key press costs one start
/// call plus the hardware's own delay to the first audio.
public final class CoreAudioInput: AudioInput, @unchecked Sendable {
    public enum Failure: Error { case noInputDevice, coreAudio(OSStatus), startTimedOut }

    /// One `start()` until `stop()` or a lost device.
    private final class Session: @unchecked Sendable {
        let handler: @Sendable (AudioInputEvent) -> Void
        let device: String
        /// The unit `start` started for this recording; audio from any other unit is dropped.
        let unit: InputUnit
        let startedAt = ContinuousClock.now
        /// Touched only on `queue`.
        var heardAudio = false
        var conversionFailures = 0

        init(handler: @escaping @Sendable (AudioInputEvent) -> Void, device: String, unit: InputUnit) {
            self.handler = handler
            self.device = device
            self.unit = unit
        }
    }

    /// Serialises building, starting, stopping and dropping the unit. The I/O thread never takes it,
    /// because stopping a unit waits for an I/O callback in progress.
    private let unitLock = NSLock()
    private var unit: InputUnit?
    private var aliveListener: (device: AudioDeviceID, block: AudioObjectPropertyListenerBlock)?
    /// Taken on the I/O thread, so held only to read or swap the session.
    private let lock = NSLock()
    private var session: Session?
    /// Converts and delivers audio in order, and handles device changes, off the I/O thread.
    private let queue = DispatchQueue(label: "com.rillo.audio-input")
    private let converter = AudioConverter()
    /// The device to record from, or `nil` for the macOS default. Read on every start, so keep it cheap.
    private let chosenDevice: @Sendable () -> AudioDeviceID?

    public init(device: @escaping @Sendable () -> AudioDeviceID?) {
        chosenDevice = device
    }

    /// Builds the unit for the device to record from now, unless it is already on it, so the next start need not.
    /// Call at launch and whenever the choice, the device list or the default input changes.
    public func prepare() {
        queue.async { [weak self] in
            guard let self else { return }
            unitLock.withLock {
                // A recording keeps its device; the next start moves to the new one.
                guard lock.withLock({ session == nil }), unit?.isCurrent(for: wantedDevice()) != true else { return }
                rebuild()
            }
        }
    }

    /// Runs `call` on its own thread and waits at most `limit` for it, because `AudioOutputUnitStart` can block for
    /// good, as it did while Audiout's aggregate device was the macOS output. Returns `nil` when the limit passes
    /// first; if the call returns after that, `late` gets its value once, on the call's thread.
    public static func callWithinLimit<T: Sendable>(_ limit: Duration, clock: any Clock<Duration>,
                                                    _ call: @escaping @Sendable () -> T,
                                                    late: @escaping @Sendable (T) -> Void) -> T? {
        let decided = NSLock()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var value: T?
        nonisolated(unsafe) var returned = false
        nonisolated(unsafe) var timedOut = false
        let timer = clock.task(after: limit) {
            decided.withLock { if !returned { timedOut = true } }
            done.signal()
        }
        Thread.detachNewThread {
            let result = call()
            let isLate = decided.withLock {
                if !timedOut {
                    value = result
                    returned = true
                }
                return timedOut
            }
            if isLate { late(result) } else { done.signal() }
        }
        done.wait()
        guard decided.withLock({ returned }) else { return nil }
        timer.cancel()
        return value
    }

    private static let startLimit: Duration = .seconds(3)

    public func start(_ handler: @escaping @Sendable (AudioInputEvent) -> Void) throws {
        try unitLock.withLock {
            /// Starts `built` for `session`, or drops it and throws if the start call passes `startLimit`.
            func startWithinLimit(_ built: InputUnit, _ session: Session) throws -> OSStatus {
                lock.withLock { self.session = session }
                let status = Self.callWithinLimit(Self.startLimit, clock: ContinuousClock()) {
                    AudioOutputUnitStart(built.audioUnit)
                } late: { _ in
                    built.dispose()
                }
                if let status { return status }
                log.error("input start on \(built.name, privacy: .public) did not return within the time limit; dropping the unit")
                // Disposing it here would block on the same stuck call. The next start builds a fresh unit.
                if unit === built { unit = nil }
                lock.withLock { self.session = nil }
                throw Failure.startTimedOut
            }

            if unit?.isCurrent(for: wantedDevice()) != true { rebuild() }
            guard let built = unit else { throw Failure.noInputDevice }
            var session = Session(handler: handler, device: built.name, unit: built)
            var status = try startWithinLimit(built, session)
            if status != noErr {
                log.error("input start on \(built.name, privacy: .public) failed (\(status, privacy: .public)); rebuilding")
                rebuild()
                if let rebuilt = unit {
                    session = Session(handler: handler, device: rebuilt.name, unit: rebuilt)
                    status = try startWithinLimit(rebuilt, session)
                }
            }
            guard status == noErr else {
                lock.withLock { self.session = nil }
                throw Failure.coreAudio(status)
            }
            let took = (ContinuousClock.now - session.startedAt) / .milliseconds(1)
            log.notice("input start: \(session.device, privacy: .public), start call took \(took, format: .fixed(precision: 1), privacy: .public) ms")
        }
    }

    public func stop() {
        lock.withLock { session = nil }
        unitLock.withLock {
            guard let unit else { return }
            AudioOutputUnitStop(unit.audioUnit)
            AudioUnitReset(unit.audioUnit, kAudioUnitScope_Global, 0)
        }
        // Lets audio already queued see the cleared session, so no handler call follows this return.
        queue.sync {}
        log.notice("input stop")
    }

    /// On the I/O thread.
    private func received(_ buffer: AVAudioPCMBuffer, from sender: InputUnit) {
        guard let session = lock.withLock({ self.session.flatMap { $0.unit === sender ? $0 : nil } }) else { return }
        nonisolated(unsafe) let buffer = buffer
        queue.async { [self] in
            guard lock.withLock({ self.session === session }) else { return }
            if !session.heardAudio {
                session.heardAudio = true
                let wait = (ContinuousClock.now - session.startedAt) / .milliseconds(1)
                log.notice("input first audio: \(wait, format: .fixed(precision: 1), privacy: .public) ms after start, \(session.device, privacy: .public)")
            }
            do {
                let samples = try converter.resampleBuffer(buffer)
                if !samples.isEmpty { session.handler(.samples(samples)) }
            } catch {
                session.conversionFailures += 1
                if session.conversionFailures <= 3 {
                    log.error("input: resample failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// On `queue`. Rebuilds the unit for the device to record from and ends a recording in progress.
    private func inputChanged(_ reason: String) {
        let lost = lock.withLock {
            defer { session = nil }
            return session
        }
        unitLock.withLock { rebuild() }
        guard let lost else { return }
        log.error("\(reason, privacy: .public) while recording; input lost")
        lost.handler(.lost)
    }

    /// Drops the unit and builds a stopped one for the chosen device, falling back to the macOS default.
    /// Call with `unitLock` held.
    private func rebuild() {
        unit?.dispose()
        unit = nil
        if let (device, block) = aliveListener {
            var address = propertyAddress(kAudioDevicePropertyDeviceIsAlive)
            AudioObjectRemovePropertyListenerBlock(device, &address, queue, block)
            aliveListener = nil
        }
        let fallback = defaultInputDevice()
        guard let device = chosenDevice() ?? fallback else {
            log.error("input: no input device")
            return
        }
        build(device)
        if unit == nil, let fallback, fallback != device {
            // The chosen device vanished between choosing it and building the unit.
            log.error("input: using the macOS default instead")
            build(fallback)
        }
    }

    private func wantedDevice() -> AudioDeviceID? { chosenDevice() ?? defaultInputDevice() }

    /// Call with `unitLock` held.
    private func build(_ device: AudioDeviceID) {
        do {
            let built = try InputUnit.make(device: device) { [weak self] sender, buffer in
                self?.received(buffer, from: sender)
            } onFailure: { [weak self] sender, status in
                // A format change mid-recording makes every render fail, so the recording ends as lost.
                guard let self else { return }
                queue.async {
                    // A unit already dropped, such as one whose start timed out, ends nothing.
                    guard self.unitLock.withLock({ self.unit === sender }) else { return }
                    self.inputChanged("audio render failed (\(status))")
                }
            }
            unit = built
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.inputChanged("input device went away") }
            var address = propertyAddress(kAudioDevicePropertyDeviceIsAlive)
            AudioObjectAddPropertyListenerBlock(device, &address, queue, block)
            aliveListener = (device, block)
            log.notice("input ready: \(built.name, privacy: .public), \(built.format.sampleRate, privacy: .public) Hz, \(built.format.channelCount, privacy: .public) ch")
        } catch {
            log.error("input: building the unit failed: \(String(describing: error), privacy: .public)")
        }
    }
}

/// A built and initialised AUHAL for one input device, stopped until `AudioOutputUnitStart`.
private final class InputUnit: @unchecked Sendable {
    let audioUnit: AudioUnit
    let device: AudioDeviceID
    let name: String
    /// Float32, non-interleaved, at the device's own rate and channel count: AUHAL does not resample input.
    let format: AVAudioFormat
    /// Filled on the I/O thread; each render is copied out before `onBuffer`.
    private let buffer: AVAudioPCMBuffer
    private let onBuffer: (InputUnit, AVAudioPCMBuffer) -> Void
    /// Called on the I/O thread on the first failed render only.
    private let onFailure: (InputUnit, OSStatus) -> Void
    /// Touched only on the I/O thread.
    private var failed = false

    private init(audioUnit: AudioUnit, device: AudioDeviceID, format: AVAudioFormat, buffer: AVAudioPCMBuffer,
                 onBuffer: @escaping (InputUnit, AVAudioPCMBuffer) -> Void, onFailure: @escaping (InputUnit, OSStatus) -> Void) {
        self.audioUnit = audioUnit
        self.device = device
        self.name = deviceName(device)
        self.format = format
        self.buffer = buffer
        self.onBuffer = onBuffer
        self.onFailure = onFailure
    }

    static func make(device: AudioDeviceID, onBuffer: @escaping (InputUnit, AVAudioPCMBuffer) -> Void,
                     onFailure: @escaping (InputUnit, OSStatus) -> Void) throws -> InputUnit {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else { throw CoreAudioInput.Failure.noInputDevice }
        var instance: AudioUnit?
        try check(AudioComponentInstanceNew(component, &instance))
        guard let audioUnit = instance else { throw CoreAudioInput.Failure.noInputDevice }
        do {
            try setProperty(audioUnit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1))
            try setProperty(audioUnit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0))
            try setProperty(audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device)
            let hardware = try getProperty(audioUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, AudioStreamBasicDescription())
            guard hardware.mSampleRate > 0, hardware.mChannelsPerFrame > 0 else { throw CoreAudioInput.Failure.noInputDevice }
            var client = AudioStreamBasicDescription(
                mSampleRate: hardware.mSampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                mChannelsPerFrame: hardware.mChannelsPerFrame, mBitsPerChannel: 32, mReserved: 0)
            try setProperty(audioUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, client)
            let maxFrames = try getProperty(audioUnit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, UInt32(0))
            guard let format = AVAudioFormat(streamDescription: &client),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(maxFrames, 4096))
            else { throw CoreAudioInput.Failure.noInputDevice }
            let unit = InputUnit(audioUnit: audioUnit, device: device, format: format, buffer: buffer,
                                 onBuffer: onBuffer, onFailure: onFailure)
            let callback = AURenderCallbackStruct(inputProc: renderInput, inputProcRefCon: Unmanaged.passUnretained(unit).toOpaque())
            try setProperty(audioUnit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, callback)
            try check(AudioUnitInitialize(audioUnit))
            return unit
        } catch {
            AudioComponentInstanceDispose(audioUnit)
            throw error
        }
    }

    /// Whether the unit is still on `wanted` and its format, so it can start as built.
    func isCurrent(for wanted: AudioDeviceID?) -> Bool {
        guard wanted == device,
              let hardware = try? getProperty(audioUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, AudioStreamBasicDescription())
        else { return false }
        return hardware.mSampleRate == format.sampleRate && hardware.mChannelsPerFrame == format.channelCount
    }

    func dispose() {
        AudioOutputUnitStop(audioUnit)
        AudioUnitUninitialize(audioUnit)
        AudioComponentInstanceDispose(audioUnit)
    }

    /// On the I/O thread.
    func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ timeStamp: UnsafePointer<AudioTimeStamp>,
                _ bus: UInt32, _ frames: UInt32) -> OSStatus {
        guard frames <= buffer.frameCapacity else { return fail(kAudioUnitErr_TooManyFramesToProcess) }
        buffer.frameLength = frames
        let status = AudioUnitRender(audioUnit, flags, timeStamp, bus, frames, buffer.mutableAudioBufferList)
        guard status == noErr else { return fail(status) }
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let to = copy.floatChannelData else { return status }
        copy.frameLength = frames
        // Reads the buffer list, not `floatChannelData`, in case the render pointed it at the unit's own memory.
        for (channel, rendered) in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList).enumerated()
        where channel < Int(format.channelCount) {
            guard let data = rendered.mData else { continue }
            to[channel].update(from: data.assumingMemoryBound(to: Float.self), count: Int(frames))
        }
        onBuffer(self, copy)
        return noErr
    }

    private func fail(_ status: OSStatus) -> OSStatus {
        if !failed {
            failed = true
            onFailure(self, status)
        }
        return status
    }
}

private let renderInput: AURenderCallback = { refCon, flags, timeStamp, bus, frames, _ in
    Unmanaged<InputUnit>.fromOpaque(refCon).takeUnretainedValue().render(flags, timeStamp, bus, frames)
}

private func check(_ status: OSStatus) throws {
    guard status == noErr else { throw CoreAudioInput.Failure.coreAudio(status) }
}

private func setProperty<T>(_ unit: AudioUnit, _ property: AudioUnitPropertyID, _ scope: AudioUnitScope,
                            _ element: AudioUnitElement, _ value: T) throws {
    try check(withUnsafePointer(to: value) {
        AudioUnitSetProperty(unit, property, scope, element, $0, UInt32(MemoryLayout<T>.size))
    })
}

private func getProperty<T>(_ unit: AudioUnit, _ property: AudioUnitPropertyID, _ scope: AudioUnitScope,
                            _ element: AudioUnitElement, _ initial: T) throws -> T {
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    try check(withUnsafeMutablePointer(to: &value) { AudioUnitGetProperty(unit, property, scope, element, $0, &size) })
    return value
}

/// The device's name and how it connects (`bltn`, `usb `, `blue`), for the logs.
private func deviceName(_ device: AudioDeviceID) -> String {
    let code = withUnsafeBytes(of: transportType(device).bigEndian) { String(decoding: $0, as: UTF8.self) }
    return "\(stringProperty(device, kAudioObjectPropertyName) ?? "unknown") [\(code)]"
}
