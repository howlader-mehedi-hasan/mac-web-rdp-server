import Foundation
import CoreMedia
import CoreMediaIO

@available(macOS 12.3, *)
class VirtualCameraProvider: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private let deviceSource: VirtualCameraDeviceSource
    
    init(clientQueue: DispatchQueue) {
        self.deviceSource = VirtualCameraDeviceSource(localizedName: "Remote Client Camera")
        super.init()
        self.provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
    }
    
    func connect(to client: CMIOExtensionClient) throws {
    }
    
    func disconnect(from client: CMIOExtensionClient) {
    }
    
    var availableProperties: Set<CMIOExtensionProperty> {
        return [.providerManufacturer, .providerName]
    }
    
    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let providerProperties = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) {
            let state = CMIOExtensionPropertyState<AnyObject>(value: "Antigravity" as NSString)
            providerProperties.setPropertyState(state, forProperty: .providerManufacturer)
        }
        if properties.contains(.providerName) {
            let state = CMIOExtensionPropertyState<AnyObject>(value: "Remote Virtual Input" as NSString)
            providerProperties.setPropertyState(state, forProperty: .providerName)
        }
        return providerProperties
    }
    
    func setProviderProperties(_ propertyStates: CMIOExtensionProviderProperties) throws {
    }
}

@available(macOS 12.3, *)
class VirtualCameraDeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private let streamSource: VirtualCameraStreamSource
    private let localizedName: String
    
    init(localizedName: String) {
        self.localizedName = localizedName
        self.streamSource = VirtualCameraStreamSource()
        super.init()
        
        let deviceID = UUID()
        self.device = CMIOExtensionDevice(localizedName: localizedName, deviceID: deviceID, legacyDeviceID: nil, source: self)
        
        do {
            try self.device.addStream(streamSource.stream)
        } catch {
            fatalError("Failed to add stream to device: \(error)")
        }
    }
    
    var availableProperties: Set<CMIOExtensionProperty> {
        return [.deviceModel]
    }
    
    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let deviceProperties = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceModel) {
            let state = CMIOExtensionPropertyState<AnyObject>(value: "RemoteClientCam-V1" as NSString)
            deviceProperties.setPropertyState(state, forProperty: .deviceModel)
        }
        return deviceProperties
    }
    
    func setDeviceProperties(_ propertyStates: CMIOExtensionDeviceProperties) throws {
    }
}

@available(macOS 12.3, *)
class VirtualCameraStreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    
    var formats: [CMIOExtensionStreamFormat] {
        let videoDescription = CMVideoFormatDescription.create(width: 1280, height: 720, pixelFormat: kCVPixelFormatType_32BGRA)
        return [CMIOExtensionStreamFormat(formatDescription: videoDescription, maxFrameDuration: CMTime(value: 1, timescale: 30), minFrameDuration: CMTime(value: 1, timescale: 30), validFrameDurations: nil)]
    }
    
    override init() {
        super.init()
        self.stream = CMIOExtensionStream(localizedName: "Remote Stream", streamID: UUID(), direction: .source, clockType: .hostTime, source: self)
    }
    
    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        return true
    }
    
    func startStream() throws {
    }
    
    func stopStream() throws {
    }
    
    var availableProperties: Set<CMIOExtensionProperty> {
        return [.streamActiveFormatIndex, .streamFrameDuration]
    }
    
    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        return CMIOExtensionStreamProperties(dictionary: [:])
    }
    
    func setStreamProperties(_ propertyStates: CMIOExtensionStreamProperties) throws {
    }
}

extension CMVideoFormatDescription {
    static func create(width: Int32, height: Int32, pixelFormat: OSType) -> CMVideoFormatDescription {
        var formatDescription: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: pixelFormat, width: width, height: height, extensions: nil, formatDescriptionOut: &formatDescription)
        return formatDescription!
    }
}
