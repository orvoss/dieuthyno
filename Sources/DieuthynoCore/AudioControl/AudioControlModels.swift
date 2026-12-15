import Foundation

/// Transport category of a macOS CoreAudio device.
public enum AudioTransportType: String, Codable, Equatable, Hashable, Sendable {
    case builtIn
    case bluetooth
    case bluetoothLE
    case usb
    case hdmi
    case displayPort
    case airPlay
    case continuityCamera
    case virtual
    case aggregate
    case pci
    case thunderbolt
    case unknown

    public var isBluetooth: Bool {
        self == .bluetooth || self == .bluetoothLE
    }

    public var isVirtualOrAggregate: Bool {
        self == .virtual || self == .aggregate
    }

    public var sortRank: Int {
        switch self {
        case .builtIn:          return 0
        case .usb:              return 1
        case .thunderbolt:      return 2
        case .pci:              return 3
        case .bluetooth:        return 4
        case .bluetoothLE:      return 5
        case .hdmi:             return 6
        case .displayPort:      return 7
        case .airPlay:          return 8
        case .continuityCamera: return 9
        case .aggregate:        return 10
        case .virtual:          return 11
        case .unknown:          return 12
        }
    }

    public func outputSymbolName(isHeadphone: Bool) -> String {
        if isBluetooth {
            return "airpodspro"
        }
        if isHeadphone {
            return "headphones"
        }
        switch self {
        case .builtIn:
            return "laptopcomputer"
        case .usb, .thunderbolt, .pci:
            return "hifispeaker"
        case .hdmi, .displayPort:
            return "display"
        case .airPlay:
            return "airplayaudio"
        case .continuityCamera:
            return "iphone"
        case .virtual, .aggregate:
            return "waveform"
        case .bluetooth, .bluetoothLE, .unknown:
            return "speaker.wave.2"
        }
    }

    public var inputSymbolName: String {
        if isBluetooth {
            return "airpodspro"
        }
        switch self {
        case .builtIn:
            return "mic"
        case .usb, .thunderbolt, .pci:
            return "music.mic"
        case .continuityCamera:
            return "iphone"
        case .virtual, .aggregate:
            return "waveform"
        default:
            return "mic"
        }
    }

    /// Maps a CoreAudio `kAudioDevicePropertyTransportType` FourCC value.
    public init(coreAudioFourCC: UInt32) {
        switch coreAudioFourCC {
        case 0x626C746E: self = .builtIn           // 'bltn'
        case 0x626C7565: self = .bluetooth         // 'blue'
        case 0x626C6561: self = .bluetoothLE       // 'blea'
        case 0x75736220: self = .usb               // 'usb '
        case 0x68646D69: self = .hdmi              // 'hdmi'
        case 0x64707274: self = .displayPort       // 'dprt'
        case 0x61697270: self = .airPlay           // 'airp'
        case 0x63637764,                           // 'ccwd' Continuity Capture Wired
             0x6363776C,                           // 'ccwl' Continuity Capture Wireless
             0x63636170:                           // 'ccap' Continuity Capture
            self = .continuityCamera
        case 0x76697274: self = .virtual           // 'virt'
        case 0x67727570,                           // 'grup' Aggregate
             0x66677270:                           // 'fgrp' Auto-Aggregate
            self = .aggregate
        case 0x70636920: self = .pci               // 'pci '
        case 0x7468756E: self = .thunderbolt       // 'thun'
        default:         self = .unknown
        }
    }
}

/// Snapshot metadata for a single macOS CoreAudio hardware device.
public struct AudioDeviceInfo: Identifiable, Equatable, Hashable, Codable, Sendable {
    public static let headphoneDataSourceFourCC: UInt32 = 0x6864706E // 'hdpn'
    public static let internalSpeakerDataSourceFourCC: UInt32 = 0x6973706B // 'ispk'

    public let id: UInt32
    public let uid: String
    public let name: String
    public let transportType: AudioTransportType
    public let hasInput: Bool
    public let hasOutput: Bool
    public let isBuiltInSpeaker: Bool
    public let isBuiltInMic: Bool
    public let isHeadphoneOutput: Bool
    public let outputDataSource: UInt32?

    public init(
        id: UInt32,
        uid: String,
        name: String,
        transportType: AudioTransportType,
        hasInput: Bool,
        hasOutput: Bool,
        isBuiltInSpeaker: Bool = false,
        isBuiltInMic: Bool = false,
        isHeadphoneOutput: Bool = false,
        outputDataSource: UInt32? = nil
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.hasInput = hasInput
        self.hasOutput = hasOutput
        self.isBuiltInSpeaker = isBuiltInSpeaker
        self.isBuiltInMic = isBuiltInMic
        self.isHeadphoneOutput = isHeadphoneOutput
        self.outputDataSource = outputDataSource
    }
}
