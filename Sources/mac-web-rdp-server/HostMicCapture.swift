import Foundation
import AVFoundation
import WebRTC

class HostMicCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private var captureSession: AVCaptureSession?
    private var audioChannel: RTCDataChannel?
    private var isRunning = false
    private let captureQueue = DispatchQueue(label: "HostMicCaptureQueue", qos: .userInteractive)
    
    init(audioChannel: RTCDataChannel?) {
        self.audioChannel = audioChannel
        super.init()
    }
    
    func start() {
        guard !isRunning else { return }
        
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            guard let self = self, granted else {
                appLog("Host Mic Access Denied", level: .error)
                return
            }
            
            self.captureQueue.async {
                self.setupCaptureSession()
            }
        }
    }
    
    private func setupCaptureSession() {
        let session = AVCaptureSession()
        
        guard let audioDevice = AVCaptureDevice.default(for: .audio) else {
            appLog("No audio input device found", level: .error)
            return
        }
        
        do {
            let input = try AVCaptureDeviceInput(device: audioDevice)
            if session.canAddInput(input) {
                session.addInput(input)
            }
            
            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(self, queue: captureQueue)
            if session.canAddOutput(output) {
                session.addOutput(output)
            }
            
            session.startRunning()
            self.captureSession = session
            self.isRunning = true
            appLog("Host microphone capture started")
        } catch {
            appLog("Error setting up host mic capture: \(error)", level: .error)
        }
    }
    
    func stop() {
        captureSession?.stopRunning()
        captureSession = nil
        isRunning = false
        appLog("Host microphone capture stopped")
    }
    
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let dataChannel = audioChannel, dataChannel.readyState == .open else { return }
        
        // Extract PCM data from sample buffer
        // Standard capture usually gives us LPCM
        
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)!.pointee
        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        let numChannels = Int(asbd.mChannelsPerFrame)
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isPlanar = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        // Correctly allocate AudioBufferList for the actual number of channels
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
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        
        if status != noErr {
            appLog("Failed to get audio buffer list: \(status)", level: .error)
            return
        }
        
        var interleavedData = Data(count: numSamples * numChannels * 2)
        
        interleavedData.withUnsafeMutableBytes { (ptr: UnsafeMutableRawBufferPointer) in
            let dst = ptr.bindMemory(to: Int16.self)
            
            if isFloat {
                for c in 0..<numChannels {
                    guard let mData = audioBufferListPtr[c].mData else { continue }
                    let srcPtr = mData.assumingMemoryBound(to: Float32.self)
                    
                    if isPlanar {
                        // Planar: Each channel in its own buffer
                        for s in 0..<numSamples {
                            dst[s * numChannels + c] = Int16(max(-1.0, min(1.0, srcPtr[s])) * 32767.0)
                        }
                    } else {
                        // Interleaved: All channels in the first buffer
                        if c == 0 {
                            for i in 0..<(numSamples * numChannels) {
                                dst[i] = Int16(max(-1.0, min(1.0, srcPtr[i])) * 32767.0)
                            }
                        }
                        break // Only process first buffer for interleaved
                    }
                }
            } else {
                // Already Int16 (unlikely for mic but good for robustness)
                for c in 0..<numChannels {
                    guard let mData = audioBufferListPtr[c].mData else { continue }
                    let srcPtr = mData.assumingMemoryBound(to: Int16.self)
                    
                    if isPlanar {
                        for s in 0..<numSamples {
                            dst[s * numChannels + c] = srcPtr[s]
                        }
                    } else {
                        if c == 0 {
                            let totalBytes = numSamples * numChannels * 2
                            memcpy(dst.baseAddress!, srcPtr, totalBytes)
                        }
                        break
                    }
                }
            }
        }
        
        dataChannel.sendData(RTCDataBuffer(data: interleavedData, isBinary: true))
    }
}
