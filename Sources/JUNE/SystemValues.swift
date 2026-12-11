import Foundation
import CoreAudio
import IOKit
import CoreGraphics

/// Direct system values. No menu traversal, no key-event roulette, no subprocess
/// in the common path.
enum Display {

    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
        RTLD_NOW
    )

    private static var getFn: GetFn? {
        guard let handle, let sym = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(sym, to: GetFn.self)
    }

    private static var setFn: SetFn? {
        guard let handle, let sym = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(sym, to: SetFn.self)
    }

    static var brightness: Float? {
        if let getFn {
            var v: Float = 0
            if getFn(CGMainDisplayID(), &v) == 0 { return max(0, min(1, v)) }
        }
        return ioBrightness()
    }

    @discardableResult
    static func setBrightness(_ target: Float) -> Bool {
        let v = max(0.02, min(1, target))
        if let setFn, setFn(CGMainDisplayID(), v) == 0 { return true }

        // IOKit fallback for built-in panels.
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("IODisplayConnect"),
                                           &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        var service = IOIteratorNext(iterator)
        while service != 0 {
            if IODisplaySetFloatParameter(service, 0, kIODisplayBrightnessKey as CFString, v) == KERN_SUCCESS {
                IOObjectRelease(service)
                return true
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return false
    }

    private static func ioBrightness() -> Float? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("IODisplayConnect"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var service = IOIteratorNext(iterator)
        while service != 0 {
            var v: Float = 0
            let ok = IODisplayGetFloatParameter(service, 0, kIODisplayBrightnessKey as CFString, &v) == KERN_SUCCESS
            IOObjectRelease(service)
            if ok { return max(0, min(1, v)) }
            service = IOIteratorNext(iterator)
        }
        return nil
    }
}

enum Audio {

    private static func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in s.utf8.prefix(4) { result = (result << 8) + UInt32(byte) }
        return result
    }

    private static func device() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &address, 0, nil, &size, &dev)
        return status == noErr ? dev : 0
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                element: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeOutput,
                                   mElement: element)
    }

    static var volume: Float? {
        let dev = device()
        guard dev != 0 else { return nil }

        var main = address(kAudioDevicePropertyVolumeScalar)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(dev, &main, 0, nil, &size, &value) == noErr, size == 4 {
            return max(0, min(1, value))
        }

        var sum: Float32 = 0
        var count: Float32 = 0
        for channel: UInt32 in [1, 2] {
            var ch = address(kAudioDevicePropertyVolumeScalar, element: channel)
            var v: Float32 = 0
            var s = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(dev, &ch, 0, nil, &s, &v) == noErr {
                sum += v
                count += 1
            }
        }
        return count > 0 ? sum / count : nil
    }

    static func setVolume(_ target: Float) {
        let dev = device()
        guard dev != 0 else { return }
        let v = Float32(max(0, min(1, target)))

        var main = address(kAudioDevicePropertyVolumeScalar)
        var value = v
        if AudioObjectSetPropertyData(dev, &main, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr {
            return
        }
        for channel: UInt32 in [1, 2] {
            var ch = address(kAudioDevicePropertyVolumeScalar, element: channel)
            var c = v
            _ = AudioObjectSetPropertyData(dev, &ch, 0, nil, UInt32(MemoryLayout<Float32>.size), &c)
        }
    }

    static var isMuted: Bool {
        let dev = device()
        guard dev != 0 else { return false }
        var a = address(kAudioDevicePropertyMute)
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &muted) == noErr else { return false }
        return muted != 0
    }

    static func setMuted(_ muted: Bool) {
        let dev = device()
        guard dev != 0 else { return }
        var a = address(kAudioDevicePropertyMute)
        var flag: UInt32 = muted ? 1 : 0
        if AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &flag) != noErr {
            // Device without a mute control: emulate with gain.
            setVolume(muted ? 0 : 0.5)
        }
    }
}
