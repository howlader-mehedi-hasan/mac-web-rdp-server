import Foundation
import CoreAudio
import CoreAudioTypes

/// Virtual Audio Device Manager for the HAL Plugin
class VirtualAudioManager {
    static let shared = VirtualAudioManager()
    
    private let deviceName = "Remote Client Mic"
    private let deviceUID = "com.antigravity.remote-mic"
    
    // Ring buffer for incoming PCM data from the network
    private var audioBuffer = CircularBuffer(capacity: 48000 * 2 * 2) // 2 seconds of 48k stereo
    
    /// Receive PCM data from WebRTC and push to the virtual device buffer
    func pushAudioData(_ data: Data) {
        audioBuffer.write(data)
    }
    
    /// Called by the Audio HAL to fetch samples for the system's "Input"
    func fetchSamples(count: Int) -> Data {
        return audioBuffer.read(count: count)
    }
}

/// Simple thread-safe circular buffer for PCM samples
struct CircularBuffer {
    private var buffer: Data
    private var head: Int = 0
    private var tail: Int = 0
    private let capacity: Int
    private let lock = NSLock()
    
    init(capacity: Int) {
        self.capacity = capacity
        self.buffer = Data(repeating: 0, count: capacity)
    }
    
    mutating func write(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        
        for byte in data {
            buffer[head] = byte
            head = (head + 1) % capacity
            if head == tail {
                tail = (tail + 1) % capacity // Drop oldest data if full
            }
        }
    }
    
    mutating func read(count: Int) -> Data {
        lock.lock()
        defer { lock.unlock() }
        
        var result = Data(capacity: count)
        for _ in 0..<count {
            if tail == head {
                result.append(0) // Underrun: output silence
            } else {
                result.append(buffer[tail])
                tail = (tail + 1) % capacity
            }
        }
        return result
    }
}

/// Interface for the AudioServerPlugIn (HAL)
/// In a real driver, these functions would be exported to the system
@_cdecl("RemoteMicPlugInMain")
public func RemoteMicPlugInMain(allocator: CFAllocator, pluginDescription: CFUUID) -> UnsafeMutableRawPointer? {
    // This is the entry point for the AudioServerPlugIn.
    // It would return a struct of function pointers (AudioServerPlugInInterface)
    // that the OS uses to query the device capabilities and fetch audio.
    return nil 
}
