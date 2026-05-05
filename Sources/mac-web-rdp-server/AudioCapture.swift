import Foundation
import ScreenCaptureKit
import CoreMedia
import WebRTC

class AudioCapture: NSObject, SCStreamOutput {
    private var stream: SCStream?
    private let audioQueue = DispatchQueue(label: "AudioCaptureQueue", qos: .userInteractive)
    private var audioChannel: RTCDataChannel?
    private var isRunning = false
    private var frameCount = 0
    
    init(audioChannel: RTCDataChannel?) {
        self.audioChannel = audioChannel
        super.init()
    }
    
    func start() {
        guard !isRunning else { return }
        
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, error in
            guard let self = self, let content = content else {
                appLog("Error getting shareable content for audio: \(error?.localizedDescription ?? "unknown")")
                return
            }
            
            // For system audio, we usually just need any filter that includes the system
            // We use the first display as the filter context, but we only capture audio
            guard let display = content.displays.first else { return }
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true // Avoid feedback loops
            
            // IMPORTANT: We only want audio, so we set width/height to 1 to minimize overhead
            // though SCStream might require a valid size even if we don't add a screen output.
            config.width = 2
            config.height = 2
            
            let newStream = SCStream(filter: filter, configuration: config, delegate: nil)
            
            do {
                try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.audioQueue)
                newStream.startCapture { error in
                    if let error = error {
                        appLog("Error starting audio capture: \(error.localizedDescription)", level: .error)
                    } else {
                        self.isRunning = true
                        self.stream = newStream
                        appLog("System audio capture started (Driverless)")
                    }
                }
            } catch {
                appLog("Failed to add audio stream output: \(error)", level: .error)
            }
        }
    }
    
    func stop() {
        stream?.stopCapture()
        stream = nil
        isRunning = false
        appLog("System audio capture stopped")
    }
    
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard let dataChannel = audioChannel, dataChannel.readyState == .open else { return }
        
        // Convert to Int16 Interleaved for efficiency and compatibility
        frameCount += 1
        if frameCount % 100 == 0 {
            appLog("Audio Samples Captured: \(CMSampleBufferGetNumSamples(sampleBuffer))", level: .debug)
        }
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)!.pointee
        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        let numChannels = Int(asbd.mChannelsPerFrame)
        
        let bufferListSize = MemoryLayout<AudioBufferList>.size + (numChannels - 1) * MemoryLayout<AudioBuffer>.size
        let bufferListRawPtr = UnsafeMutableRawPointer.allocate(byteCount: bufferListSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        let bufferListPtr = bufferListRawPtr.bindMemory(to: AudioBufferList.self, capacity: 1)
        bufferListPtr.pointee.mNumberBuffers = UInt32(numChannels)
        let audioBufferListPtr = UnsafeMutableAudioBufferListPointer(bufferListPtr)
        defer { bufferListRawPtr.deallocate() }
        
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPtr.unsafeMutablePointer,
            bufferListSize: bufferListSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        
        if status != noErr { return }
        
        let isPlanar = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        var interleavedData = Data(count: numSamples * numChannels * 2)
        
        interleavedData.withUnsafeMutableBytes { (ptr: UnsafeMutableRawBufferPointer) in
            let dst = ptr.bindMemory(to: Int16.self)
            let buffers = audioBufferListPtr
            
            if isPlanar && numChannels >= 2 {
                let leftPtr = buffers[0].mData!.assumingMemoryBound(to: Float32.self)
                let rightPtr = buffers[1].mData!.assumingMemoryBound(to: Float32.self)
                
                for s in 0..<numSamples {
                    dst[s * 2] = Int16(max(-1.0, min(1.0, leftPtr[s])) * 32767.0)
                    dst[s * 2 + 1] = Int16(max(-1.0, min(1.0, rightPtr[s])) * 32767.0)
                }
            } else if !isPlanar {
                let srcPtr = buffers[0].mData!.assumingMemoryBound(to: Float32.self)
                for i in 0..<(numSamples * numChannels) {
                    dst[i] = Int16(max(-1.0, min(1.0, srcPtr[i])) * 32767.0)
                }
            }
        }
        
        dataChannel.sendData(RTCDataBuffer(data: interleavedData, isBinary: true))
    }
}
