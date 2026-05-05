import Foundation

/// Centralized logging system that writes to a file and broadcasts to Host Control Panel
final class AppLogger: @unchecked Sendable {
    static let shared = AppLogger()
    
    private let logDir = "/Library/Logs/MacWebRDP"
    private let logFileName = "server.log"
    private var logFileHandle: FileHandle?
    private let queue = DispatchQueue(label: "AppLoggerQueue")
    
    /// In-memory ring buffer of recent log lines for new WebSocket connections
    private var ringBuffer: [String] = []
    private let maxRingSize = 500
    
    /// Callbacks for live WebSocket log streaming
    private var listeners: [UUID: (String) -> Void] = [:]
    
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
    
    private init() {
        setupLogFile()
    }
    
    private func setupLogFile() {
        let fm = FileManager.default
        
        // Create log directory if it doesn't exist
        if !fm.fileExists(atPath: logDir) {
            try? fm.createDirectory(atPath: logDir, withIntermediateDirectories: true)
        }
        
        let logPath = (logDir as NSString).appendingPathComponent(logFileName)
        
        // Create the file if it doesn't exist
        if !fm.fileExists(atPath: logPath) {
            fm.createFile(atPath: logPath, contents: nil)
        }
        
        logFileHandle = FileHandle(forWritingAtPath: logPath)
        logFileHandle?.seekToEndOfFile()
    }
    
    /// Main logging method
    func log(_ message: String, level: LogLevel = .info, file: String = #file, line: Int = #line) {
        let timestamp = dateFormatter.string(from: Date())
        let filename = (file as NSString).lastPathComponent.replacingOccurrences(of: ".swift", with: "")
        let formattedLine = "[\(timestamp)] [\(level.rawValue)] [\(filename):\(line)] \(message)"
        
        queue.async { [weak self] in
            guard let self = self else { return }
            
            // Write to log file
            if let data = (formattedLine + "\n").data(using: .utf8) {
                self.logFileHandle?.write(data)
            }
            
            // Add to ring buffer
            self.ringBuffer.append(formattedLine)
            if self.ringBuffer.count > self.maxRingSize {
                self.ringBuffer.removeFirst()
            }
            
            // Broadcast to all listeners
            for listener in self.listeners.values {
                listener(formattedLine)
            }
            
            // Also print to stdout for development
            print(formattedLine)
        }
    }
    
    /// Register a listener for live log streaming (returns an ID to unregister)
    func addListener(_ callback: @escaping (String) -> Void) -> UUID {
        let id = UUID()
        queue.sync {
            listeners[id] = callback
        }
        return id
    }
    
    /// Unregister a listener
    func removeListener(_ id: UUID) {
        _ = queue.sync {
            listeners.removeValue(forKey: id)
        }
    }
    
    /// Get recent log lines (for initial load when panel connects)
    func getRecentLogs() -> [String] {
        return queue.sync { ringBuffer }
    }
    
    /// Flush and close log file handle
    func close() {
        logFileHandle?.closeFile()
        logFileHandle = nil
    }
    
    enum LogLevel: String {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
        case debug = "DEBUG"
    }
}

/// Global convenience functions
func appLog(_ message: String, level: AppLogger.LogLevel = .info, file: String = #file, line: Int = #line) {
    AppLogger.shared.log(message, level: level, file: file, line: line)
}
