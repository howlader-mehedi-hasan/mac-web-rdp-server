import Vapor
import Foundation
import CoreGraphics


actor ConnectionManager {
    static let shared = ConnectionManager()
    var handlers: [ObjectIdentifier: WebSocketHandler] = [:]
    
    func add(handler: WebSocketHandler) {
        handlers[ObjectIdentifier(handler)] = handler
        ServiceManager.shared.updateClientCount(handlers.count)
        appLog("Client connected (total: \(handlers.count))")
    }
    
    func remove(handler: WebSocketHandler) {
        handlers.removeValue(forKey: ObjectIdentifier(handler))
        ServiceManager.shared.updateClientCount(handlers.count)
        appLog("Client disconnected (total: \(handlers.count))")
    }
    
    func broadcastSettings() {
        for handler in handlers.values {
            handler.sendSettingsUpdate()
        }
    }
    
    /// Forcefully disconnect all clients (used when stopping service)
    func disconnectAll() {
        appLog("Disconnecting all clients (\(handlers.count) active)")
        for handler in handlers.values {
            handler.send(json: ["type": "service_stopped"])
            handler.cleanup()
        }
        handlers.removeAll()
        ServiceManager.shared.updateClientCount(0)
    }
    
    /// Force-stop specific hardware streams on ALL clients
    func forceStopAudio() {
        for handler in handlers.values {
            handler.audioCapture?.stop()
        }
        appLog("Force-stopped audio on all clients")
    }
    
    func forceStopHostMic() {
        for handler in handlers.values {
            handler.hostMicCapture?.stop()
        }
        appLog("Force-stopped host mic on all clients")
    }
    
    func forceStopClientCamera() {
        for handler in handlers.values {
            handler.send(json: ["type": "force_stop_camera"])
        }
        ClientInputOrchestrator.shared.stopCamera()
        appLog("Force-stopped client camera on all clients")
    }
    
    func forceStopClientMic() {
        for handler in handlers.values {
            handler.send(json: ["type": "force_stop_mic"])
        }
        ClientInputOrchestrator.shared.stopMic()
        appLog("Force-stopped client mic on all clients")
    }
    
    func broadcastMaintenance(_ enabled: Bool) {
        for handler in handlers.values {
            handler.send(json: ["type": "maintenance_mode", "enabled": enabled])
        }
    }
}

func getLocalIPAddress() -> String? {
    var address: String?
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    if getifaddrs(&ifaddr) == 0 {
        var ptr = ifaddr
        while ptr != nil {
            defer { ptr = ptr?.pointee.ifa_next }
            let interface = ptr?.pointee
            let addrFamily = interface?.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: (interface?.ifa_name)!)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(interface?.ifa_addr, socklen_t((interface?.ifa_addr.pointee.sa_len)!), &hostname, socklen_t(hostname.count), nil, socklen_t(0), NI_NUMERICHOST)
                    address = String(cString: hostname)
                }
            }
        }
        freeifaddrs(ifaddr)
    }
    return address
}

@main
struct WebRDPServer {
    static func main() async throws {
        if #available(macOS 11.0, *) {
            _ = CGRequestScreenCaptureAccess()
        }
        
        appLog("MacWebRDP Server starting...")
        
        let env = try Environment.detect()
        let localIP = getLocalIPAddress() ?? "localhost"
        
        // Determine Public directory path
        let publicDir: String
        let devApp = try await Application.make(env)
        let localPublicDir = devApp.directory.workingDirectory + "Public/"
        try await devApp.asyncShutdown()
        
        let systemPublicDir = "/Library/Application Support/MacWebRDP/Public/"
        
        if FileManager.default.fileExists(atPath: localPublicDir + "index.html") {
            publicDir = localPublicDir
        } else if FileManager.default.fileExists(atPath: systemPublicDir) {
            publicDir = systemPublicDir
        } else {
            publicDir = localPublicDir
        }
        
        appLog("Public directory: \(publicDir)")
        
        // =============================================
        // Primary RDP Server (Port 8080)
        // =============================================
        let app = try await Application.make(env)
        app.middleware.use(FileMiddleware(publicDirectory: publicDir))
        
        app.get { req async throws -> Response in
            return try await req.fileio.asyncStreamFile(at: publicDir + "index.html")
        }
        
        app.webSocket("ws") { req, ws in
            // Check maintenance mode
            if HostSettings.shared.maintenanceMode {
                let handler = WebSocketHandler(ws: ws)
                handler.send(json: ["type": "maintenance_mode", "enabled": true])
                _ = ws.close()
                return
            }
            
            let handler = WebSocketHandler(ws: ws)
            Task { await ConnectionManager.shared.add(handler: handler) }
            handler.start()
            
            ws.onClose.whenComplete { _ in
                Task { await ConnectionManager.shared.remove(handler: handler) }
            }
        }
        
        app.http.server.configuration.hostname = "0.0.0.0"
        app.http.server.configuration.port = HostSettings.shared.rdpPort
        
        ServiceManager.shared.setRdpApp(app)
        
        // =============================================
        // Host Control Server
        // =============================================
        let controlApp = try await Application.make(env)
        controlApp.http.server.configuration.hostname = "0.0.0.0"
        controlApp.http.server.configuration.port = HostSettings.shared.controlPort
        controlApp.middleware.use(FileMiddleware(publicDirectory: publicDir))
        
        controlApp.get { req async throws -> Response in
            return try await req.fileio.asyncStreamFile(at: publicDir + "host.html")
        }
        
        // --- Settings API ---
        controlApp.get("settings") { req -> HostSettings in
            return HostSettings.shared
        }
        
        controlApp.post("settings") { req -> HTTPStatus in
            struct SettingsUpdate: Codable {
                var allowHostAudio: Bool
                var allowClientCamera: Bool
                var allowClientMic: Bool
                var allowHostMicToClient: Bool
                var allowClientMuteControl: Bool
                var rdpPassword: String?
                var rdpPort: Int?
                var controlPort: Int?
            }
            let update = try req.content.decode(SettingsUpdate.self)
            let settings = HostSettings.shared
            
            // Detect what changed and force-stop hardware if needed
            if settings.allowHostAudio && !update.allowHostAudio {
                Task { await ConnectionManager.shared.forceStopAudio() }
            }
            if settings.allowHostMicToClient && !update.allowHostMicToClient {
                Task { await ConnectionManager.shared.forceStopHostMic() }
            }
            if settings.allowClientCamera && !update.allowClientCamera {
                Task { await ConnectionManager.shared.forceStopClientCamera() }
            }
            if settings.allowClientMic && !update.allowClientMic {
                Task { await ConnectionManager.shared.forceStopClientMic() }
            }
            
            settings.allowHostAudio = update.allowHostAudio
            settings.allowClientCamera = update.allowClientCamera
            settings.allowClientMic = update.allowClientMic
            settings.allowHostMicToClient = update.allowHostMicToClient
            settings.allowClientMuteControl = update.allowClientMuteControl
            
            if let newPassword = update.rdpPassword {
                settings.rdpPassword = newPassword
            }
            if let newRdpPort = update.rdpPort {
                settings.rdpPort = newRdpPort
            }
            if let newControlPort = update.controlPort {
                settings.controlPort = newControlPort
            }
            
            appLog("Settings updated — Audio:\(update.allowHostAudio) Camera:\(update.allowClientCamera) Mic:\(update.allowClientMic) HostMic:\(update.allowHostMicToClient) Mute:\(update.allowClientMuteControl) PwdUpdated:\(update.rdpPassword != nil)")
            
            Task {
                await ConnectionManager.shared.broadcastSettings()
            }
            return .ok
        }
        
        // --- Service Control API ---
        controlApp.get("service", "status") { req -> Response in
            let status = ServiceManager.shared.getStatus()
            let data = try JSONSerialization.data(withJSONObject: status)
            return Response(status: .ok, headers: ["Content-Type": "application/json"], body: .init(data: data))
        }
        
        controlApp.post("service", "stop") { req -> HTTPStatus in
            appLog("Service stop requested from Host Control Panel")
            Task {
                await ServiceManager.shared.stopService()
            }
            return .ok
        }
        
        controlApp.post("service", "start") { req -> HTTPStatus in
            appLog("Service start requested from Host Control Panel")
            Task {
                try await ServiceManager.shared.startService(env: env, publicDir: publicDir)
            }
            return .ok
        }
        
        // --- Maintenance Mode API ---
        controlApp.post("maintenance") { req -> HTTPStatus in
            struct MaintenanceUpdate: Codable {
                var enabled: Bool
            }
            let update = try req.content.decode(MaintenanceUpdate.self)
            HostSettings.shared.maintenanceMode = update.enabled
            appLog("Maintenance mode \(update.enabled ? "ENABLED" : "DISABLED")")
            
            Task {
                await ConnectionManager.shared.broadcastMaintenance(update.enabled)
            }
            return .ok
        }
        
        // --- Startup Toggle API ---
        controlApp.post("startup", "toggle") { req -> Response in
            let isInstalled = ServiceManager.shared.isDaemonInstalled()
            let success: Bool
            if isInstalled {
                success = ServiceManager.shared.uninstallDaemon()
            } else {
                success = ServiceManager.shared.installDaemon()
            }
            
            let result: [String: Any] = [
                "success": success,
                "runOnStartup": ServiceManager.shared.isDaemonInstalled()
            ]
            let data = try JSONSerialization.data(withJSONObject: result)
            return Response(status: .ok, headers: ["Content-Type": "application/json"], body: .init(data: data))
        }
        
        // --- Log Streaming WebSocket ---
        controlApp.webSocket("logs") { req, ws in
            appLog("Log viewer connected")
            
            // Send recent log history first
            let recentLogs = AppLogger.shared.getRecentLogs()
            for line in recentLogs {
                ws.send(line)
            }
            
            // Register for live updates
            let listenerId = AppLogger.shared.addListener { line in
                ws.send(line)
            }
            
            ws.onClose.whenComplete { _ in
                AppLogger.shared.removeListener(listenerId)
                appLog("Log viewer disconnected")
            }
        }
        
        // =============================================
        // Startup Banner
        // =============================================
        appLog("==========================================")
        appLog("🚀 Remote Desktop Server: http://\(localIP):8080")
        appLog("⚙️  Host Control Panel:    http://\(localIP):8081")
        appLog("==========================================")
        
        print("\n" + String(repeating: "=", count: 50))
        print("🚀 Remote Desktop Server: http://\(localIP):8080")
        print("⚙️  Host Control Panel:    http://\(localIP):8081")
        print(String(repeating: "=", count: 50) + "\n")
        
        // Run both apps
        async let appResult: () = app.execute()
        async let controlResult: () = controlApp.execute()
        
        _ = try await [appResult, controlResult]
        
        try await app.asyncShutdown()
        try await controlApp.asyncShutdown()
    }
}
