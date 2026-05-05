import Foundation
import Vapor

/// Manages the RDP service lifecycle and LaunchDaemon registration
final class ServiceManager: @unchecked Sendable {
    static let shared = ServiceManager()
    
    private let queue = DispatchQueue(label: "ServiceManagerQueue")
    
    private var rdpApp: Application?
    private var isRunning = false
    private var startTime: Date?
    private let daemonLabel = "com.macwebrdp.server"
    private let daemonPlistPath = "/Library/LaunchDaemons/com.macwebrdp.server.plist"
    private let installDir = "/Library/Application Support/MacWebRDP"
    
    private init() {}
    
    // MARK: - Service Status
    
    var serviceRunning: Bool {
        queue.sync { isRunning }
    }
    
    var uptime: TimeInterval {
        queue.sync {
            guard let start = startTime else { return 0 }
            return Date().timeIntervalSince(start)
        }
    }
    
    func getStatus() -> [String: Any] {
        return [
            "running": serviceRunning,
            "uptime": Int(uptime),
            "connectedClients": connectedClientCount,
            "runOnStartup": isDaemonInstalled()
        ]
    }
    
    var connectedClientCount: Int {
        // This will be updated by ConnectionManager
        return _connectedClientCount
    }
    
    private var _connectedClientCount: Int = 0
    
    func updateClientCount(_ count: Int) {
        queue.sync {
            _connectedClientCount = count
        }
    }
    
    // MARK: - Service Start/Stop
    
    func setRdpApp(_ app: Application) {
        queue.sync {
            self.rdpApp = app
            self.isRunning = true
            self.startTime = Date()
        }
    }
    
    func startService(env: Environment, publicDir: String) async throws {
        guard !serviceRunning else {
            appLog("Service already running", level: .warning)
            return
        }
        
        appLog("Starting RDP service...")
        
        let app = try await Application.make(env)
        app.middleware.use(FileMiddleware(publicDirectory: publicDir))
        
        app.get { req async throws -> Response in
            return try await req.fileio.asyncStreamFile(at: publicDir + "index.html")
        }
        
        app.webSocket("ws") { req, ws in
            let handler = WebSocketHandler(ws: ws)
            Task { await ConnectionManager.shared.add(handler: handler) }
            handler.start()
            
            ws.onClose.whenComplete { _ in
                Task { await ConnectionManager.shared.remove(handler: handler) }
            }
        }
        
        app.http.server.configuration.hostname = "0.0.0.0"
        app.http.server.configuration.port = HostSettings.shared.rdpPort
        
        queue.sync {
            self.rdpApp = app
            self.isRunning = true
            self.startTime = Date()
        }
        
        HostSettings.shared.serviceRunning = true
        
        appLog("RDP service started on port \(HostSettings.shared.rdpPort)")
        
        Task {
            try await app.execute()
        }
    }
    
    func stopService() async {
        appLog("Stopping RDP service...")
        
        // Disconnect all clients first
        await ConnectionManager.shared.disconnectAll()
        
        let app = queue.sync { self.rdpApp }
        
        if let app = app {
            try? await app.asyncShutdown()
        }
        
        queue.sync {
            self.rdpApp = nil
            self.isRunning = false
            self.startTime = nil
        }
        
        HostSettings.shared.serviceRunning = false
        appLog("RDP service stopped")
    }
    
    // MARK: - LaunchDaemon Management
    
    func isDaemonInstalled() -> Bool {
        return FileManager.default.fileExists(atPath: daemonPlistPath)
    }
    
    func installDaemon() -> Bool {
        let binaryPath = installDir + "/mac-web-rdp-server"
        
        let plistContent = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(daemonLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(binaryPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>WorkingDirectory</key>
            <string>\(installDir)</string>
            <key>StandardOutPath</key>
            <string>/Library/Logs/MacWebRDP/server.log</string>
            <key>StandardErrorPath</key>
            <string>/Library/Logs/MacWebRDP/server.log</string>
        </dict>
        </plist>
        """
        
        do {
            try plistContent.write(toFile: daemonPlistPath, atomically: true, encoding: .utf8)
            
            // Set correct permissions
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/chmod")
            process.arguments = ["644", daemonPlistPath]
            try process.run()
            process.waitUntilExit()
            
            // Load the daemon
            let loadProcess = Process()
            loadProcess.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            loadProcess.arguments = ["load", daemonPlistPath]
            try loadProcess.run()
            loadProcess.waitUntilExit()
            
            HostSettings.shared.runOnStartup = true
            appLog("LaunchDaemon installed and loaded")
            return true
        } catch {
            appLog("Failed to install LaunchDaemon: \(error)", level: .error)
            return false
        }
    }
    
    func uninstallDaemon() -> Bool {
        do {
            // Unload the daemon first
            let unloadProcess = Process()
            unloadProcess.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            unloadProcess.arguments = ["unload", daemonPlistPath]
            try unloadProcess.run()
            unloadProcess.waitUntilExit()
            
            // Remove the plist file
            try FileManager.default.removeItem(atPath: daemonPlistPath)
            
            HostSettings.shared.runOnStartup = false
            appLog("LaunchDaemon uninstalled")
            return true
        } catch {
            appLog("Failed to uninstall LaunchDaemon: \(error)", level: .error)
            return false
        }
    }
}
