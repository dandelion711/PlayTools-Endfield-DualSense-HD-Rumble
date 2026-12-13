import Foundation
import UIKit

let settings = PlaySettings.shared

@objc public final class PlaySettings: NSObject {
    @objc public static let shared = PlaySettings()

    let bundleIdentifier = Bundle.main.infoDictionary?["CFBundleIdentifier"] as? String ?? ""
    let settingsUrl: URL
    var settingsData: AppSettingsData

    override init() {
        settingsUrl = URL(fileURLWithPath: "/Users/\(NSUserName())/Library/Containers/io.playcover.PlayCover")
            .appendingPathComponent("App Settings")
            .appendingPathComponent("\(bundleIdentifier).plist")
        do {
            let data = try Data(contentsOf: settingsUrl)
            settingsData = try PropertyListDecoder().decode(AppSettingsData.self, from: data)
        } catch {
            settingsData = AppSettingsData()
            print("[PlayTools] PlaySettings decode failed.\n%@")
        }
    }

    lazy var discordActivity = settingsData.discordActivity

    lazy var keymapping = settingsData.keymapping

    lazy var notch = settingsData.notch

    lazy var sensitivity = settingsData.sensitivity / 100

    @objc lazy var bypass = settingsData.bypass

    @objc lazy var windowSizeHeight = CGFloat(settingsData.windowHeight)

    @objc lazy var windowSizeWidth = CGFloat(settingsData.windowWidth)

    @objc lazy var inverseScreenValues = settingsData.inverseScreenValues

    @objc lazy var adaptiveDisplay = settingsData.resolution == 0 ? false : true

    @objc lazy var resizableWindow = settingsData.resolution == 6 ? true : false

    @objc lazy var deviceModel = settingsData.iosDeviceModel as NSString

    @objc lazy var oemID: NSString = {
        switch settingsData.iosDeviceModel {
        case "iPad6,7":
            return "J98aAP"
        case "iPad8,6":
            return "J320xAP"
        case "iPad13,8":
            return "J522AP"
        case "iPad14,5":
            return "A2436"
        case "iPad16,6":
            return "A2925"
        case "iPhone14,3":
            return "A2645"
        case "iPhone15,3":
            return "A2896"
        case "iPhone16,2":
            return "A2849"
        case "iPhone17,2":
            return "A3084"
        default:
            return "J320xAP"
        }
    }()

    @objc lazy var playChain = settingsData.playChain

    @objc lazy var playChainDebugging = settingsData.playChainDebugging

    @objc lazy var windowFixMethod = settingsData.windowFixMethod

    @objc lazy var customScaler = settingsData.customScaler

    @objc lazy var rootWorkDir = settingsData.rootWorkDir

    @objc lazy var noKMOnInput = settingsData.noKMOnInput

    @objc lazy var enableScrollWheel = settingsData.enableScrollWheel

    @objc lazy var hideTitleBar = settingsData.hideTitleBar

    @objc lazy var floatingWindow = settingsData.floatingWindow

    @objc lazy var displayRotation = settingsData.displayRotation

    @objc lazy var checkMicPermissionSync = settingsData.checkMicPermissionSync

    @objc lazy var limitMotionUpdateFrequency = settingsData.limitMotionUpdateFrequency

    @objc lazy var disableBuiltinMouse = settingsData.disableBuiltinMouse

    @objc lazy var blockSleepSpamming = settingsData.blockSleepSpamming

    @objc lazy var ignoreUnityKeyboardInitializationError = settingsData.ignoreUnityKeyboardInitializationError

    @objc lazy var hapticsEnabled = settingsData.hapticsEnabled

    @objc lazy var hapticsIntensity = settingsData.hapticsIntensity

    @objc lazy var hapticsMinPulseMs = settingsData.hapticsMinPulseMs

    @objc lazy var hapticsEndfieldMotion = settingsData.hapticsEndfieldMotion
    @objc lazy var hapticsEndfieldPunch = settingsData.hapticsEndfieldPunch
    @objc lazy var hapticsEndfieldProbe = settingsData.hapticsEndfieldProbe
    @objc lazy var hapticsEndfieldPCM = settingsData.hapticsEndfieldPCM

    @objc lazy var hapticsCoreHapticsProxy = settingsData.hapticsCoreHapticsProxy
}

struct AppSettingsData: Codable {
    var keymapping = true
    var sensitivity: Float = 50

    var disableTimeout = false
    var iosDeviceModel = "iPad13,8"
    var windowWidth = 1920
    var windowHeight = 1080
    var customScaler = 2.0
    var resolution = 2
    var aspectRatio = 1
    var displayRotation = 0
    var notch = false
    var bypass = false
    var discordActivity = DiscordActivity()
    var version = "2.0.0"
    var playChain = false
    var playChainDebugging = false
    var inverseScreenValues = false
    var windowFixMethod = 0
    var rootWorkDir = true
    var noKMOnInput = false
    var enableScrollWheel = true
    var hideTitleBar = false
    var floatingWindow = false
    var checkMicPermissionSync = false
    var limitMotionUpdateFrequency = false
    var disableBuiltinMouse = false
    var resizableAspectRatioType = 0
    var resizableAspectRatioWidth = 0
    var resizableAspectRatioHeight = 0
    var blockSleepSpamming = false
    var ignoreUnityKeyboardInitializationError = false
    var hapticsEnabled = true
    var hapticsIntensity: Float = 1.0
    var hapticsMinPulseMs = 35
    var hapticsCoreHapticsProxy = false
    var hapticsEndfieldMotion = false
    var hapticsEndfieldPunch = false
    var hapticsEndfieldProbe = false
    var hapticsEndfieldPCM = false

    enum CodingKeys: String, CodingKey {
        case keymapping, sensitivity, disableTimeout, iosDeviceModel, windowWidth, windowHeight
        case customScaler, resolution, aspectRatio, displayRotation, notch, bypass, discordActivity
        case version, playChain, playChainDebugging, inverseScreenValues, windowFixMethod, rootWorkDir
        case noKMOnInput, enableScrollWheel, hideTitleBar, floatingWindow, checkMicPermissionSync
        case limitMotionUpdateFrequency, disableBuiltinMouse, resizableAspectRatioType
        case resizableAspectRatioWidth, resizableAspectRatioHeight, blockSleepSpamming
        case ignoreUnityKeyboardInitializationError
        case hapticsEnabled, hapticsIntensity, hapticsMinPulseMs, hapticsCoreHapticsProxy
        case hapticsEndfieldMotion, hapticsEndfieldPunch, hapticsEndfieldProbe, hapticsEndfieldPCM
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try decodeInputAndDisplay(from: container)
        try decodeRuntimeAndHaptics(from: container)
    }

    private mutating func decodeInputAndDisplay(from container: KeyedDecodingContainer<CodingKeys>) throws {
        keymapping = try container.decodeOrDefault(.keymapping, default: true)
        sensitivity = try container.decodeOrDefault(.sensitivity, default: 50)
        disableTimeout = try container.decodeOrDefault(.disableTimeout, default: false)
        iosDeviceModel = try container.decodeOrDefault(.iosDeviceModel, default: "iPad13,8")
        windowWidth = try container.decodeOrDefault(.windowWidth, default: 1920)
        windowHeight = try container.decodeOrDefault(.windowHeight, default: 1080)
        customScaler = try container.decodeOrDefault(.customScaler, default: 2.0)
        resolution = try container.decodeOrDefault(.resolution, default: 2)
        aspectRatio = try container.decodeOrDefault(.aspectRatio, default: 1)
        displayRotation = try container.decodeOrDefault(.displayRotation, default: 0)
        notch = try container.decodeOrDefault(.notch, default: false)
        inverseScreenValues = try container.decodeOrDefault(.inverseScreenValues, default: false)
        windowFixMethod = try container.decodeOrDefault(.windowFixMethod, default: 0)
        hideTitleBar = try container.decodeOrDefault(.hideTitleBar, default: false)
        floatingWindow = try container.decodeOrDefault(.floatingWindow, default: false)
        resizableAspectRatioType = try container.decodeOrDefault(.resizableAspectRatioType, default: 0)
        resizableAspectRatioWidth = try container.decodeOrDefault(.resizableAspectRatioWidth, default: 0)
        resizableAspectRatioHeight = try container.decodeOrDefault(.resizableAspectRatioHeight, default: 0)
    }

    private mutating func decodeRuntimeAndHaptics(from container: KeyedDecodingContainer<CodingKeys>) throws {
        bypass = try container.decodeOrDefault(.bypass, default: false)
        discordActivity = try container.decodeOrDefault(.discordActivity, default: DiscordActivity())
        version = try container.decodeOrDefault(.version, default: "2.0.0")
        playChain = try container.decodeOrDefault(.playChain, default: false)
        playChainDebugging = try container.decodeOrDefault(.playChainDebugging, default: false)
        rootWorkDir = try container.decodeOrDefault(.rootWorkDir, default: true)
        noKMOnInput = try container.decodeOrDefault(.noKMOnInput, default: false)
        enableScrollWheel = try container.decodeOrDefault(.enableScrollWheel, default: true)
        checkMicPermissionSync = try container.decodeOrDefault(.checkMicPermissionSync, default: false)
        limitMotionUpdateFrequency = try container.decodeOrDefault(.limitMotionUpdateFrequency, default: false)
        disableBuiltinMouse = try container.decodeOrDefault(.disableBuiltinMouse, default: false)
        blockSleepSpamming = try container.decodeOrDefault(.blockSleepSpamming, default: false)
        ignoreUnityKeyboardInitializationError = try container.decodeOrDefault(
            .ignoreUnityKeyboardInitializationError,
            default: false
        )
        hapticsEnabled = try container.decodeOrDefault(.hapticsEnabled, default: true)
        hapticsIntensity = try container.decodeOrDefault(.hapticsIntensity, default: 1.0)
        hapticsMinPulseMs = try container.decodeOrDefault(.hapticsMinPulseMs, default: 35)
        hapticsEndfieldMotion = try container.decodeOrDefault(.hapticsEndfieldMotion, default: false)
        hapticsEndfieldPunch = try container.decodeOrDefault(.hapticsEndfieldPunch, default: false)
        hapticsEndfieldProbe = try container.decodeOrDefault(.hapticsEndfieldProbe, default: false)
        hapticsEndfieldPCM = try container.decodeOrDefault(.hapticsEndfieldPCM, default: false)
        hapticsCoreHapticsProxy = try container.decodeOrDefault(.hapticsCoreHapticsProxy, default: false)
    }
}

private extension KeyedDecodingContainer {
    func decodeOrDefault<T: Decodable>(_ key: Key, default defaultValue: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? defaultValue
    }
}
