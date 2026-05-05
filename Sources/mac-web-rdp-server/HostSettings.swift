import Vapor

final class HostSettings: Codable, Content, @unchecked Sendable {
    static let shared = HostSettings()
    
    // Use system path when running as daemon, fallback to local for development
    private static let filePath: URL = {
        let systemPath = "/Library/Application Support/MacWebRDP/host_settings.json"
        let fm = FileManager.default
        let systemDir = "/Library/Application Support/MacWebRDP"
        if fm.fileExists(atPath: systemDir) || fm.isWritableFile(atPath: "/Library/Application Support") {
            return URL(fileURLWithPath: systemPath)
        }
        return URL(fileURLWithPath: "host_settings.json")
    }()
    
    // Feature toggles
    private var _allowHostAudio: Bool = true
    private var _allowClientCamera: Bool = true
    private var _allowClientMic: Bool = true
    private var _allowHostMicToClient: Bool = true
    private var _allowClientMuteControl: Bool = true
    
    // Service management
    private var _serviceRunning: Bool = true
    private var _maintenanceMode: Bool = false
    private var _runOnStartup: Bool = false
    
    // Configuration
    private var _rdpPassword: String = "admin"
    private var _rdpPort: Int = 8080
    private var _controlPort: Int = 8081
    
    var allowHostAudio: Bool {
        get { queue.sync { _allowHostAudio } }
        set { queue.sync { _allowHostAudio = newValue; save() } }
    }
    
    var allowClientCamera: Bool {
        get { queue.sync { _allowClientCamera } }
        set { queue.sync { _allowClientCamera = newValue; save() } }
    }
    
    var allowClientMic: Bool {
        get { queue.sync { _allowClientMic } }
        set { queue.sync { _allowClientMic = newValue; save() } }
    }
    
    var allowHostMicToClient: Bool {
        get { queue.sync { _allowHostMicToClient } }
        set { queue.sync { _allowHostMicToClient = newValue; save() } }
    }
    
    var allowClientMuteControl: Bool {
        get { queue.sync { _allowClientMuteControl } }
        set { queue.sync { _allowClientMuteControl = newValue; save() } }
    }
    
    var serviceRunning: Bool {
        get { queue.sync { _serviceRunning } }
        set { queue.sync { _serviceRunning = newValue; save() } }
    }
    
    var maintenanceMode: Bool {
        get { queue.sync { _maintenanceMode } }
        set { queue.sync { _maintenanceMode = newValue; save() } }
    }
    
    var runOnStartup: Bool {
        get { queue.sync { _runOnStartup } }
        set { queue.sync { _runOnStartup = newValue; save() } }
    }
    
    var rdpPassword: String {
        get { queue.sync { _rdpPassword } }
        set { queue.sync { _rdpPassword = newValue; save() } }
    }
    
    var rdpPort: Int {
        get { queue.sync { _rdpPort } }
        set { queue.sync { _rdpPort = newValue; save() } }
    }
    
    var controlPort: Int {
        get { queue.sync { _controlPort } }
        set { queue.sync { _controlPort = newValue; save() } }
    }
    
    private let queue = DispatchQueue(label: "HostSettingsQueue")
    
    enum CodingKeys: String, CodingKey {
        case _allowHostAudio = "allowHostAudio"
        case _allowClientCamera = "allowClientCamera"
        case _allowClientMic = "allowClientMic"
        case _allowHostMicToClient = "allowHostMicToClient"
        case _allowClientMuteControl = "allowClientMuteControl"
        case _serviceRunning = "serviceRunning"
        case _maintenanceMode = "maintenanceMode"
        case _runOnStartup = "runOnStartup"
        case _rdpPassword = "rdpPassword"
        case _rdpPort = "rdpPort"
        case _controlPort = "controlPort"
    }
    
    private init() {
        load()
    }
    
    func update(from other: HostSettings) {
        self.allowHostAudio = other.allowHostAudio
        self.allowClientCamera = other.allowClientCamera
        self.allowClientMic = other.allowClientMic
        self.allowHostMicToClient = other.allowHostMicToClient
        self.allowClientMuteControl = other.allowClientMuteControl
        self.rdpPassword = other.rdpPassword
        self.rdpPort = other.rdpPort
        self.controlPort = other.controlPort
    }
    
    /// Returns only the feature toggles relevant to clients
    func clientSettings() -> [String: Any] {
        return queue.sync {
            return [
                "allowHostAudio": _allowHostAudio,
                "allowClientCamera": _allowClientCamera,
                "allowClientMic": _allowClientMic,
                "allowHostMicToClient": _allowHostMicToClient,
                "allowClientMuteControl": _allowClientMuteControl,
                "maintenanceMode": _maintenanceMode
            ]
        }
    }
    
    /// Returns all settings for the host control panel
    func toDictionary() -> [String: Any] {
        return queue.sync {
            return [
                "allowHostAudio": _allowHostAudio,
                "allowClientCamera": _allowClientCamera,
                "allowClientMic": _allowClientMic,
                "allowHostMicToClient": _allowHostMicToClient,
                "allowClientMuteControl": _allowClientMuteControl,
                "serviceRunning": _serviceRunning,
                "maintenanceMode": _maintenanceMode,
                "runOnStartup": _runOnStartup,
                "rdpPassword": _rdpPassword,
                "rdpPort": _rdpPort,
                "controlPort": _controlPort
            ]
        }
    }
    
    private func save() {
        do {
            // Ensure directory exists
            let dir = HostSettings.filePath.deletingLastPathComponent().path
            if !FileManager.default.fileExists(atPath: dir) {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
            let data = try JSONEncoder().encode(self)
            try data.write(to: HostSettings.filePath)
        } catch {
            // Use print here since AppLogger may not be initialized yet during first save
            print("Error saving host settings: \(error)")
        }
    }
    
    private func load() {
        do {
            let data = try Data(contentsOf: HostSettings.filePath)
            let decoded = try JSONDecoder().decode(HostSettings.self, from: data)
            queue.sync {
                self._allowHostAudio = decoded._allowHostAudio
                self._allowClientCamera = decoded._allowClientCamera
                self._allowClientMic = decoded._allowClientMic
                self._allowHostMicToClient = decoded._allowHostMicToClient
                self._allowClientMuteControl = decoded._allowClientMuteControl
                self._serviceRunning = decoded._serviceRunning
                self._maintenanceMode = decoded._maintenanceMode
                self._runOnStartup = decoded._runOnStartup
                self._rdpPassword = decoded._rdpPassword
                self._rdpPort = decoded._rdpPort
                self._controlPort = decoded._controlPort
            }
        } catch {
            print("Using default host settings (could not load persistence file)")
        }
    }
}
