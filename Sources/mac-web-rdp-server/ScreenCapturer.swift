import Foundation
import ScreenCaptureKit
import WebRTC
import CoreMedia
import AppKit

class ScreenCapturer: RTCVideoCapturer, SCStreamOutput {
    var streams: [CGDirectDisplayID: SCStream] = [:]
    var frameCount = 0
    var isMultiMode = false
    
    
    // For Multi-Mode stitching
    var compositeBuffer: CVPixelBuffer?
    var displayLayouts: [CGDirectDisplayID: CGRect] = [:]
    var totalBounds: CGRect = .zero
    let captureQueue = DispatchQueue(label: "ScreenCaptureQueue", qos: .userInteractive)
    
    func startCapture(displayID: CGDirectDisplayID? = nil, isMulti: Bool = false) {
        self.stopCapture()
        self.isMultiMode = isMulti
        
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, error in
            guard let self = self, let content = content else { return }
            
            if isMulti {
                self.setupMultiCapture(displays: content.displays)
            } else {
                let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
                if let display = display {
                    self.setupSingleCapture(display: display)
                }
            }
        }
    }
    
    private func setupSingleCapture(display: SCDisplay) {
        let bounds = CGDisplayBounds(display.displayID)
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = Int(bounds.width)
        config.height = Int(bounds.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 5
        config.showsCursor = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        self.streams[display.displayID] = stream
        
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
            stream.startCapture { error in
                if let error = error { appLog("Error starting stream: \(error)", level: .error) }
            }
        } catch {
            appLog("Failed to add output: \(error)", level: .error)
        }
    }

    
    private func setupMultiCapture(displays: [SCDisplay]) {
        var minX: CGFloat = .greatestFiniteMagnitude
        var minY: CGFloat = .greatestFiniteMagnitude
        var maxX: CGFloat = -.greatestFiniteMagnitude
        var maxY: CGFloat = -.greatestFiniteMagnitude
        
        displayLayouts.removeAll()
        
        // 1. Calculate the union of all display bounds to find the total desktop area
        for display in displays {
            let bounds = CGDisplayBounds(display.displayID)
            minX = min(minX, bounds.origin.x)
            minY = min(minY, bounds.origin.y)
            maxX = max(maxX, bounds.origin.x + bounds.size.width)
            maxY = max(maxY, bounds.origin.y + bounds.size.height)
        }
        
        totalBounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        appLog("Total Desktop Bounds: \(totalBounds)")
        
        // 2. Map each display to its relative position in the combined canvas
        for display in displays {
            let bounds = CGDisplayBounds(display.displayID)
            displayLayouts[display.displayID] = CGRect(
                x: bounds.origin.x - minX,
                y: bounds.origin.y - minY,
                width: bounds.size.width,
                height: bounds.size.height
            )
            
            // Start capturing each display
            setupSingleCapture(display: display)
        }
        
        // 3. Create the composite buffer for the total area
        let attrs = [
            kCVPixelBufferCGImageCompatibilityKey: kCFBooleanTrue!,
            kCVPixelBufferCGBitmapContextCompatibilityKey: kCFBooleanTrue!
        ] as CFDictionary
        
        CVPixelBufferCreate(kCFAllocatorDefault, Int(totalBounds.width), Int(totalBounds.height), kCVPixelFormatType_32BGRA, attrs, &compositeBuffer)
        
        // Clear the buffer to black
        if let composite = compositeBuffer {
            CVPixelBufferLockBaseAddress(composite, [])
            let baseAddress = CVPixelBufferGetBaseAddress(composite)
            let height = CVPixelBufferGetHeight(composite)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(composite)
            memset(baseAddress, 0, height * bytesPerRow)
            CVPixelBufferUnlockBaseAddress(composite, [])
        }
    }


    
    func stopCapture() {
        for stream in streams.values {
            stream.stopCapture(completionHandler: nil)
        }
        streams.removeAll()
        compositeBuffer = nil
    }
    
    static func getAllDisplays(completion: @escaping ([SCDisplay]) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, error in
            completion(content?.displays ?? [])
        }
    }
    
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        
        if isMultiMode {
            handleMultiFrame(pixelBuffer: pixelBuffer, from: stream)
        } else {
            sendFrame(pixelBuffer)
        }
    }
    
    private func handleMultiFrame(pixelBuffer: CVPixelBuffer, from stream: SCStream) {
        guard let composite = compositeBuffer else { return }
        
        // Find which display this is (we'll need to store the ID in the stream or lookup)
        // For now, we can match by dimensions or maintain a map of stream to ID
        // Simplified: find ID where stream matches
        guard let displayID = streams.first(where: { $0.value === stream })?.key,
              let layout = displayLayouts[displayID] else { return }
        
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        CVPixelBufferLockBaseAddress(composite, [])
        
        let srcWidth = CVPixelBufferGetWidth(pixelBuffer)
        let srcHeight = CVPixelBufferGetHeight(pixelBuffer)
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let srcBase = CVPixelBufferGetBaseAddress(pixelBuffer)!
        
        let dstBytesPerRow = CVPixelBufferGetBytesPerRow(composite)
        let dstBase = CVPixelBufferGetBaseAddress(composite)!
        
        let startX = Int(layout.origin.x)
        let startY = Int(layout.origin.y)
        
        for row in 0..<srcHeight {
            let srcRow = srcBase.advanced(by: row * srcBytesPerRow)
            let dstRow = dstBase.advanced(by: (startY + row) * dstBytesPerRow + (startX * 4))
            memcpy(dstRow, srcRow, srcWidth * 4)
        }
        
        CVPixelBufferUnlockBaseAddress(composite, [])
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
        
        sendFrame(composite)
    }
    
    private func sendFrame(_ pixelBuffer: CVPixelBuffer) {
        let rtcPixelBuffer = RTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        let timeStampNs = Int64(Date().timeIntervalSince1970 * 1_000_000_000)
        let videoFrame = RTCVideoFrame(buffer: rtcPixelBuffer, rotation: ._0, timeStampNs: timeStampNs)
        self.delegate?.capturer(self, didCapture: videoFrame)
    }
}




