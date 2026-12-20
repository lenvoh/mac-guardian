import Foundation
import CoreAudio

enum CoreAudioError: Error, CustomStringConvertible {
    case propertySizeFailed(OSStatus)
    case propertyReadFailed(OSStatus)
    case propertyWriteFailed(OSStatus)

    var description: String {
        switch self {
        case .propertySizeFailed(let s): return "CoreAudio 读取属性大小失败（\(s)）"
        case .propertyReadFailed(let s): return "CoreAudio 读取属性失败（\(s)）"
        case .propertyWriteFailed(let s): return "CoreAudio 写入属性失败（\(s)）"
        }
    }
}

struct AudioDevice: Equatable {
    let id: UInt32
    let uid: String
    let name: String
    let manufacturer: String
    let transport: String
    let outputChannels: Int
    let isDefaultOutput: Bool
    let isDefaultSystemOutput: Bool
}

struct AudioSnapshot: Equatable {
    let defaultOutputID: UInt32
    let defaultSystemOutputID: UInt32
    let devices: [AudioDevice]

    var defaultDevice: AudioDevice? { device(id: defaultOutputID) }
    var defaultUID: String? { defaultDevice?.uid }

    func device(id: UInt32) -> AudioDevice? { devices.first { $0.id == id } }
    func device(uid: String) -> AudioDevice? { devices.first { $0.uid == uid } }
}

/// Direct CoreAudio access, ported from the old `sb-audio-state.swift` probe.
/// All calls are process-local and take microseconds, so polling is cheap.
final class CoreAudioProbe {
    private let systemObject = AudioObjectID(kAudioObjectSystemObject)

    private func address(_ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                         _ element: UInt32 = 0) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private func getU32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: UInt32 = 0) -> UInt32? {
        var a = address(selector, scope, element)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var value: UInt32 = 0
        let status = AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return value
    }

    private func getString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var a = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value)
        guard status == noErr, let unwrapped = value else { return "" }
        return unwrapped.takeRetainedValue() as String
    }

    private func outputChannels(_ id: AudioObjectID) throws -> Int {
        var a = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)
        var size = UInt32(0)
        let sizeStatus = AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size)
        guard sizeStatus == noErr, size > 0 else {
            if sizeStatus != noErr { throw CoreAudioError.propertySizeFailed(sizeStatus) }
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { raw.deallocate() }
        let status = AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw)
        guard status == noErr else { throw CoreAudioError.propertyReadFailed(status) }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func transportName(_ value: UInt32) -> String {
        let bytes = [UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff),
                     UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    func snapshot() throws -> AudioSnapshot {
        var devicesAddress = address(kAudioHardwarePropertyDevices)
        var devicesSize = UInt32(0)
        let sizeStatus = AudioObjectGetPropertyDataSize(systemObject, &devicesAddress, 0, nil, &devicesSize)
        guard sizeStatus == noErr else { throw CoreAudioError.propertySizeFailed(sizeStatus) }
        let count = Int(devicesSize) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        if count > 0 {
            let status = AudioObjectGetPropertyData(systemObject, &devicesAddress, 0, nil, &devicesSize, &ids)
            guard status == noErr else { throw CoreAudioError.propertyReadFailed(status) }
        }
        guard let defaultOutput = getU32(systemObject, kAudioHardwarePropertyDefaultOutputDevice) else {
            throw CoreAudioError.propertyReadFailed(-1)
        }
        let defaultSystem = getU32(systemObject, kAudioHardwarePropertyDefaultSystemOutputDevice) ?? 0

        var devices: [AudioDevice] = []
        for id in ids {
            let channels = try outputChannels(id)
            if channels == 0 { continue }
            let transport = getU32(id, kAudioDevicePropertyTransportType) ?? 0
            devices.append(AudioDevice(
                id: id,
                uid: getString(id, kAudioDevicePropertyDeviceUID),
                name: getString(id, kAudioObjectPropertyName),
                manufacturer: getString(id, kAudioObjectPropertyManufacturer),
                transport: transportName(transport),
                outputChannels: channels,
                isDefaultOutput: id == defaultOutput,
                isDefaultSystemOutput: id == defaultSystem))
        }
        return AudioSnapshot(defaultOutputID: defaultOutput,
                             defaultSystemOutputID: defaultSystem,
                             devices: devices)
    }

    /// Writes `kAudioHardwarePropertyDefaultOutputDevice`.
    func setDefaultOutput(_ id: UInt32) -> Bool {
        var device = id
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectSetPropertyData(systemObject, &a, 0, nil,
                                                UInt32(MemoryLayout<AudioObjectID>.size), &device)
        return status == noErr
    }
}
