import Foundation
import Vapor
import WebRTC

class WebSocketHandler: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate {
    let ws: Vapor.WebSocket
    var isAuthenticated = false
    
    let factory: RTCPeerConnectionFactory
    var peerConnection: RTCPeerConnection?
    var dataChannel: RTCDataChannel?
    
    var videoSource: RTCVideoSource?
    var videoTrack: RTCVideoTrack?
    var audioTrack: RTCAudioTrack?
    var audioCapture: AudioCapture?
    var audioDataChannel: RTCDataChannel?
    var screenCapturer: ScreenCapturer?
    var hostMicCapture: HostMicCapture?
    var hostMicDataChannel: RTCDataChannel?
    let inputInjector = InputInjector()
    
    // Track pending selection if requested before setupWebRTC
    var pendingDisplayID: UInt32?
    var pendingMultiMode = false

    
    init(ws: Vapor.WebSocket) {
        self.ws = ws
        
        // Initialize WebRTC
        RTCInitializeSSL()
        let decoderFactory = RTCDefaultVideoDecoderFactory()
        let encoderFactory = RTCDefaultVideoEncoderFactory()
        self.factory = RTCPeerConnectionFactory(encoderFactory: encoderFactory, decoderFactory: decoderFactory)
        
        super.init()
    }
    
    func start() {
        ws.onText { [weak self] ws, text in
            self?.handleMessage(text)
        }
        ws.onClose.whenComplete { [weak self] _ in
            self?.cleanup()
        }
    }
    
    func handleMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
              let type = json["type"] as? String else { return }
        
        if type == "auth" {
            if let password = json["password"] as? String, password == HostSettings.shared.rdpPassword {
                isAuthenticated = true
                send(json: ["type": "auth_success"])
                
                // Send display list
                ScreenCapturer.getAllDisplays { [weak self] displays in
                    let displayList = displays.map { [
                        "id": $0.displayID,
                        "width": $0.width,
                        "height": $0.height,
                        "name": "Monitor \($0.displayID)"
                    ]}
                    self?.send(json: [
                        "type": "display_list",
                        "displays": displayList
                    ])
                }
                self.sendSettingsUpdate()
            } else {
                send(json: ["type": "auth_error"])
                _ = ws.close()
            }
            return
        }
        
        guard isAuthenticated else { return }
        
        switch type {
        case "offer":
            if let sdpStr = json["sdp"] as? String, !sdpStr.isEmpty {
                handleOffer(sdp: sdpStr)
            }
        case "candidate":
            if let candidateDict = json["candidate"] as? [String: Any],
               let sdp = candidateDict["candidate"] as? String,
               let sdpMid = candidateDict["sdpMid"] as? String,
               let sdpMLineIndex = candidateDict["sdpMLineIndex"] as? Int32,
               !sdp.isEmpty {
                let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: sdpMLineIndex, sdpMid: sdpMid)
                peerConnection?.add(candidate, completionHandler: { _ in })
            }
        case "select_display":
            if let val = json["id"] as? String, val == "multi" {
                if let sc = screenCapturer {
                    activateMultiMode(sc)
                } else {
                    pendingMultiMode = true
                    pendingDisplayID = nil
                    appLog("Pending Multi-Monitor Mode")
                }
            } else if let displayID = json["id"] as? UInt32 {
                if let sc = screenCapturer {
                    appLog("Switching to display: \(displayID)")
                    sc.startCapture(displayID: displayID)
                    inputInjector.setDisplay(displayID)
                } else {
                    pendingDisplayID = displayID
                    pendingMultiMode = false
                    appLog("Pending display: \(displayID)")
                }
            }
        case "answer":
            if let sdpStr = json["sdp"] as? String, !sdpStr.isEmpty {
                let answerDescription = RTCSessionDescription(type: .answer, sdp: sdpStr)
                peerConnection?.setRemoteDescription(answerDescription, completionHandler: { error in
                    if let error = error {
                        print("Error setting remote answer: \(error)")
                    }
                })
            }
        default:
            break
        }
    }

    
    func handleOffer(sdp: String) {
        setupWebRTC()
        
        let offerDescription = RTCSessionDescription(type: .offer, sdp: sdp)
        peerConnection?.setRemoteDescription(offerDescription, completionHandler: { [weak self] error in
            guard error == nil else {
                appLog("Error setting remote description: \(String(describing: error))", level: .error)
                return
            }
            
            self?.peerConnection?.answer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil), completionHandler: { answerDesc, error in
                guard let answer = answerDesc else { return }
                
                self?.peerConnection?.setLocalDescription(answer, completionHandler: { error in
                    guard error == nil else { return }
                    
                    self?.send(json: [
                        "type": "answer",
                        "sdp": answer.sdp
                    ])
                })
            })
        })
    }
    
    func setupWebRTC() {
        let config = RTCConfiguration()
        config.iceServers = []
        config.sdpSemantics = .unifiedPlan
        
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        peerConnection = factory.peerConnection(with: config, constraints: constraints, delegate: self)
        
        // Setup video
        videoSource = factory.videoSource()
        if let source = videoSource {
            videoTrack = factory.videoTrack(with: source, trackId: "video0")
            if let track = videoTrack {
                peerConnection?.add(track, streamIds: ["stream0"])
            }
            
            // Setup Native Microphone Track
            let audioConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            let audioSource = factory.audioSource(with: audioConstraints)
            audioTrack = factory.audioTrack(with: audioSource, trackId: "audio_mic")
            if let aTrack = audioTrack {
                peerConnection?.add(aTrack, streamIds: ["stream0"])
            }
            
            // Setup Audio Data Channel (for Desktop Audio)
            let audioConfig = RTCDataChannelConfiguration()
            audioConfig.isOrdered = true
            audioDataChannel = peerConnection?.dataChannel(forLabel: "audio-channel", configuration: audioConfig)
            
            let hostMicConfig = RTCDataChannelConfiguration()
            hostMicConfig.isOrdered = false
            hostMicConfig.maxRetransmits = 0
            hostMicDataChannel = peerConnection?.dataChannel(forLabel: "host-mic-channel", configuration: hostMicConfig)
            
            // Initialize the separate AudioCapture component (Driverless Desktop Audio)
            audioCapture = AudioCapture(audioChannel: audioDataChannel)
            hostMicCapture = HostMicCapture(audioChannel: hostMicDataChannel)
            
            screenCapturer = ScreenCapturer(delegate: source)
            
            // Apply pending selection if any
            if pendingMultiMode {
                activateMultiMode(screenCapturer!)
            } else if let id = pendingDisplayID {
                screenCapturer?.startCapture(displayID: id)
                inputInjector.setDisplay(id)
            } else {
                // Default fallback if nothing pending
                screenCapturer?.startCapture()
                inputInjector.setDisplay(nil)
            }
        }
    }
    
    private func activateMultiMode(_ sc: ScreenCapturer) {
        appLog("Activating Multi-Monitor Mode")
        sc.startCapture(isMulti: true)
        
        ScreenCapturer.getAllDisplays { [weak self] displays in
            var minX: CGFloat = .greatestFiniteMagnitude
            var minY: CGFloat = .greatestFiniteMagnitude
            var maxX: CGFloat = -.greatestFiniteMagnitude
            var maxY: CGFloat = -.greatestFiniteMagnitude
            for display in displays {
                let bounds = CGDisplayBounds(display.displayID)
                minX = min(minX, bounds.origin.x)
                minY = min(minY, bounds.origin.y)
                maxX = max(maxX, bounds.origin.x + bounds.size.width)
                maxY = max(maxY, bounds.origin.y + bounds.size.height)
            }
            let totalBounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            self?.inputInjector.setMultiMode(totalBounds: totalBounds)
        }
    }

    
    func send(json: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: json, options: []),
           let text = String(data: data, encoding: .utf8) {
            ws.send(text)
        }
    }
    
    func cleanup() {
        screenCapturer?.stopCapture()
        audioCapture?.stop()
        hostMicCapture?.stop()
        peerConnection?.close()
        peerConnection = nil
    }
    
    func sendSettingsUpdate() {
        send(json: [
            "type": "settings_update",
            "settings": HostSettings.shared.clientSettings()
        ])
    }
    
    // MARK: - RTCPeerConnectionDelegate
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        send(json: [
            "type": "candidate",
            "candidate": [
                "candidate": candidate.sdp,
                "sdpMid": candidate.sdpMid ?? "",
                "sdpMLineIndex": candidate.sdpMLineIndex
            ]
        ])
    }
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        appLog("Data channel opened from remote")
        self.dataChannel = dataChannel
        self.dataChannel?.delegate = self
    }
    
    // Support for incoming tracks from client (Unified Plan)
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd receiver: RTCRtpReceiver, streams: [RTCMediaStream]) {
        guard let track = receiver.track else { return }
        appLog("Received track from client: \(track.kind)")
        
        if let videoTrack = track as? RTCVideoTrack {
            // Attach a renderer to capture frames for the virtual camera
            videoTrack.add(ClientVideoRenderer())
        } else if track is RTCAudioTrack {
            // Incoming audio would typically need an RTC Audio Sink (if available in this build)
            appLog("Client mic track active")
        }
    }
    
    // MARK: - RTCDataChannelDelegate
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {}
    
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        // Only handle string messages (JSON)
        guard !buffer.isBinary else { return }
        
        guard let json = try? JSONSerialization.jsonObject(with: buffer.data, options: []) as? [String: Any],
              let type = json["type"] as? String else { return }
              
        if type == "toggle_host_mute" {
            toggleHostMute()
            return
        }
        
        if type == "toggle_audio_stream" {
            guard HostSettings.shared.allowHostAudio else { return }
            if let enabled = json["enabled"] as? Bool {
                if enabled {
                    audioCapture?.start()
                } else {
                    audioCapture?.stop()
                }
            }
            return
        }
        
        if type == "toggle_host_mic_stream" {
            guard HostSettings.shared.allowHostMicToClient else { return }
            if let enabled = json["enabled"] as? Bool {
                if enabled {
                    hostMicCapture?.start()
                } else {
                    hostMicCapture?.stop()
                }
            }
            return
        }
        
        if type == "toggle_mic_stream" {
            guard HostSettings.shared.allowClientMic else { return }
            if let enabled = json["enabled"] as? Bool {
                audioTrack?.isEnabled = enabled
            }
            return
        }

        // --- Client-to-Host Input Controls ---
        if type == "start_virtual_camera" {
            guard HostSettings.shared.allowClientCamera else { return }
            ClientInputOrchestrator.shared.startCamera()
            return
        }
        if type == "stop_virtual_camera" {
            ClientInputOrchestrator.shared.stopCamera()
            return
        }
        if type == "start_virtual_mic" {
            guard HostSettings.shared.allowClientMic else { return }
            ClientInputOrchestrator.shared.startMic()
            return
        }
        if type == "stop_virtual_mic" {
            ClientInputOrchestrator.shared.stopMic()
            return
        }
        
        if type == "scroll" || type == "mousemove" || type == "mousedown" || type == "mouseup" || type == "mousemove_relative" {
             // Basic input is always allowed, but mute control is specific
        }
        
        inputInjector.handleInput(json: json, type: type)
    }
    
    private func toggleHostMute() {
        guard HostSettings.shared.allowClientMuteControl else { return }
        let scriptSource = """
        set currentVolume to output muted of (get volume settings)
        if currentVolume is true then
            set volume without output muted
        else
            set volume with output muted
        end if
        """
        if let script = NSAppleScript(source: scriptSource) {
            var errorInfo: NSDictionary?
            script.executeAndReturnError(&errorInfo)
            if let error = errorInfo {
                appLog("Error toggling host mute: \(error)", level: .error)
            }
        }
    }
}

/// Helper class to receive video frames from the client camera stream
class ClientVideoRenderer: NSObject, RTCVideoRenderer {
    func setSize(_ size: CGSize) {}
    
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame = frame else { return }
        // The frame contains a CVPixelBuffer if it's coming from a hardware decoder
        if let pixelBuffer = (frame.buffer as? RTCCVPixelBuffer)?.pixelBuffer {
            ClientInputOrchestrator.shared.handleVideoFrame(pixelBuffer)
        }
    }
}
