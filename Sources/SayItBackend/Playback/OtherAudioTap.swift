import CoreAudio
import Foundation

/// Captures every other app's audio on one output device and replays it there
/// at a lower volume. The system removes the tap if this process exits.
///
/// Use from one queue at a time; Core Audio calls here can block.
final class OtherAudioTap {
    struct Route: Equatable {
        let deviceID: AudioObjectID
        let sampleRate: Double

        static func current() throws -> Route {
            let deviceID: AudioObjectID = try AudioObjectID.system.value(
                of: kAudioHardwarePropertyDefaultOutputDevice,
                default: kAudioObjectUnknown
            )
            guard deviceID != kAudioObjectUnknown else {
                throw OtherAudioTapError.noOutputDevice
            }
            return Route(
                deviceID: deviceID,
                sampleRate: try deviceID.value(
                    of: kAudioDevicePropertyNominalSampleRate,
                    default: 0
                )
            )
        }
    }

    let renderer: OtherAudioRenderer
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    /// Starts listening without changing what is audible.
    init(route: Route) throws {
        renderer = OtherAudioRenderer(sampleRate: route.sampleRate)
        do {
            try start(on: route)
        } catch {
            invalidate()
            throw error
        }
    }

    deinit {
        invalidate()
    }

    /// Mutes the original audio and replays it through the renderer instead.
    /// Call only after the renderer has detected audio: without permission the
    /// tap stays silent, and muting would then silence every other app.
    func replaceOriginalAudio() throws {
        var description = try tapID.object(
            of: kAudioTapPropertyDescription,
            as: CATapDescription.self
        )
        description.muteBehavior = .mutedWhenTapped
        var address = AudioObjectPropertyAddress(kAudioTapPropertyDescription)
        try check(
            withUnsafePointer(to: &description) {
                AudioObjectSetPropertyData(
                    tapID,
                    &address,
                    0,
                    nil,
                    UInt32(MemoryLayout<CATapDescription>.size),
                    $0
                )
            },
            "mute original audio"
        )
        renderer.startReplaying()
    }

    func invalidate() {
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        ioProcID = nil
        aggregateID = kAudioObjectUnknown
        tapID = kAudioObjectUnknown
    }

    private func start(on route: Route) throws {
        let deviceUID = try route.deviceID.object(
            of: kAudioDevicePropertyDeviceUID,
            as: CFString.self
        ) as String

        let description = CATapDescription(
            excludingProcesses: [try Self.currentProcessObject()],
            deviceUID: deviceUID,
            stream: 0
        )
        description.name = "Say It volume control"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(
            AudioHardwareCreateProcessTap(description, &tapID),
            "create tap"
        )

        let format: AudioStreamBasicDescription = try tapID.value(
            of: kAudioTapPropertyFormat,
            default: AudioStreamBasicDescription()
        )
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              format.mBitsPerChannel == 32 else {
            throw OtherAudioTapError.unsupportedFormat
        }

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Say It volume control",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: deviceUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]
        try check(
            AudioHardwareCreateAggregateDevice(
                composition as CFDictionary,
                &aggregateID
            ),
            "create aggregate device"
        )

        try check(
            AudioDeviceCreateIOProcIDWithBlock(
                &ioProcID,
                aggregateID,
                nil
            ) { [renderer] _, input, _, output, _ in
                renderer.render(input: input, output: output)
            },
            "create audio callback"
        )
        try disableHardwareInputs()
        try check(AudioDeviceStart(aggregateID, ioProcID), "start tap")
    }

    /// Headsets can expose a microphone on the same device. Only the tap may be
    /// read; leaving other inputs enabled would open the microphone.
    private func disableHardwareInputs() throws {
        guard let ioProcID else { return }
        var streams = AudioObjectPropertyAddress(
            kAudioDevicePropertyStreams,
            scope: kAudioObjectPropertyScopeInput
        )
        var byteCount: UInt32 = 0
        try check(
            AudioObjectGetPropertyDataSize(
                aggregateID,
                &streams,
                0,
                nil,
                &byteCount
            ),
            "count input streams"
        )
        let streamCount = Int(byteCount) / MemoryLayout<AudioObjectID>.size
        guard streamCount > 0 else {
            throw OtherAudioTapError.unsupportedFormat
        }
        guard streamCount > 1 else { return }

        typealias Usage = AudioHardwareIOProcStreamUsage
        let flagsOffset = MemoryLayout<Usage>.offset(of: \.mStreamIsOn)!
        let usageSize = flagsOffset + streamCount * MemoryLayout<UInt32>.size
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: max(usageSize, MemoryLayout<Usage>.size),
            alignment: MemoryLayout<Usage>.alignment
        )
        defer { storage.deallocate() }
        let usage = storage.bindMemory(to: Usage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(
            ioProcID,
            to: UnsafeMutableRawPointer.self
        )
        usage.pointee.mNumberStreams = UInt32(streamCount)
        for index in 0..<streamCount {
            storage.storeBytes(
                of: index == streamCount - 1 ? 1 : 0,
                toByteOffset: flagsOffset + index * MemoryLayout<UInt32>.size,
                as: UInt32.self
            )
        }
        var address = AudioObjectPropertyAddress(
            kAudioDevicePropertyIOProcStreamUsage,
            scope: kAudioObjectPropertyScopeInput
        )
        try check(
            AudioObjectSetPropertyData(
                aggregateID,
                &address,
                0,
                nil,
                UInt32(usageSize),
                storage
            ),
            "disable hardware inputs"
        )
    }

    private static func currentProcessObject() throws -> AudioObjectID {
        var pid = getpid()
        var processID = AudioObjectID(kAudioObjectUnknown)
        var byteCount = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            kAudioHardwarePropertyTranslatePIDToProcessObject
        )
        try check(
            AudioObjectGetPropertyData(
                .system,
                &address,
                UInt32(MemoryLayout<pid_t>.size),
                &pid,
                &byteCount,
                &processID
            ),
            "find own audio process"
        )
        guard processID != kAudioObjectUnknown else {
            throw OtherAudioTapError.ownProcessNotFound
        }
        return processID
    }
}

private func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else {
        throw OtherAudioTapError.coreAudio(operation, status)
    }
}

private extension AudioObjectPropertyAddress {
    init(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) {
        self.init(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

private extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    func value<Value: BitwiseCopyable>(
        of selector: AudioObjectPropertySelector,
        default defaultValue: Value
    ) throws -> Value {
        var value = defaultValue
        var byteCount = UInt32(MemoryLayout<Value>.size)
        var address = AudioObjectPropertyAddress(selector)
        try check(
            AudioObjectGetPropertyData(
                self,
                &address,
                0,
                nil,
                &byteCount,
                &value
            ),
            "read property \(selector)"
        )
        return value
    }

    func object<Object: AnyObject>(
        of selector: AudioObjectPropertySelector,
        as _: Object.Type
    ) throws -> Object {
        var object: Unmanaged<Object>?
        var byteCount = UInt32(MemoryLayout<Unmanaged<Object>?>.size)
        var address = AudioObjectPropertyAddress(selector)
        try check(
            withUnsafeMutablePointer(to: &object) {
                AudioObjectGetPropertyData(
                    self,
                    &address,
                    0,
                    nil,
                    &byteCount,
                    $0
                )
            },
            "read property \(selector)"
        )
        guard let object else {
            throw OtherAudioTapError.coreAudio("read property \(selector)", noErr)
        }
        return object.takeRetainedValue()
    }
}
