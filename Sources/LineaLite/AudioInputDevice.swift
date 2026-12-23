import CoreAudio
import Foundation

enum AudioCaptureMode: String, CaseIterable, Codable, Equatable, Sendable {
  case softGateOnly = "soft_gate_only"
  case standard = "standard"
  case nearFieldFocus = "near_field_focus"

  static let defaultMode: AudioCaptureMode = .softGateOnly

  var title: String {
    switch self {
    case .softGateOnly: "极速降噪（默认秒启 · 近场门限抗干扰，不压低后台音频）"
    case .standard: "标准直录（秒启 · 安静环境原始高保真）"
    case .nearFieldFocus: "深度隔离 VPIO（极嘈杂多人可选 · 启动约 0.5 秒）"
    }
  }

  var shortTitle: String {
    switch self {
    case .softGateOnly: "极速降噪"
    case .standard: "标准直录"
    case .nearFieldFocus: "深度隔离"
    }
  }

  var usesVoiceProcessing: Bool {
    self == .nearFieldFocus
  }

  var usesNearFieldSoftGate: Bool {
    self == .nearFieldFocus || self == .softGateOnly
  }
}

struct AudioInputDevice: Equatable, Sendable {
  let id: UInt32
  let uid: String
  let name: String
  let isBuiltIn: Bool
  let isBluetooth: Bool
  let isDefault: Bool
}

enum AudioInputSelection: Equatable, Hashable, Sendable {
  case systemDefault
  case builtInPreferred
  case deviceUID(String)

  static let builtInStorageValue = "__builtin__"

  init(storedValue: String?) {
    guard let raw = storedValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      self = .systemDefault
      return
    }
    if raw == Self.builtInStorageValue {
      self = .builtInPreferred
    } else {
      self = .deviceUID(raw)
    }
  }

  var storageValue: String? {
    switch self {
    case .systemDefault: nil
    case .builtInPreferred: Self.builtInStorageValue
    case .deviceUID(let uid): uid
    }
  }
}

/// Resolves which explicit CoreAudio input device to bind (if any).
/// Returns `nil` when macOS System Default should be used directly.
func resolvedAudioInputDevice(
  selection: AudioInputSelection,
  available: [AudioInputDevice]
) -> AudioInputDevice? {
  switch selection {
  case .systemDefault:
    return nil
  case .builtInPreferred:
    return available.first(where: \.isBuiltIn)
  case .deviceUID(let uid):
    return available.first(where: { $0.uid == uid })
  }
}

/// Resolves which explicit CoreAudio input device ID to bind (if any), skipping CoreAudio HAL
/// enumeration completely when `.systemDefault` is selected.
func resolvedAudioInputDeviceID(selection: AudioInputSelection) -> AudioDeviceID? {
  if selection == .systemDefault { return nil }
  return resolvedAudioInputDevice(selection: selection, available: availableAudioInputDevices())?.id
}

/// Returns the effective input device (for menu display & diagnostics), falling back
/// to the system default device when no explicit override matches.
func effectiveAudioInputDevice(
  selection: AudioInputSelection,
  available: [AudioInputDevice]
) -> AudioInputDevice? {
  resolvedAudioInputDevice(selection: selection, available: available)
    ?? available.first(where: \.isDefault)
}

func audioInputSelectionSummary(
  selection: AudioInputSelection,
  available: [AudioInputDevice]
) -> String {
  switch selection {
  case .systemDefault:
    if let current = available.first(where: \.isDefault) {
      return "跟随系统（\(current.name)）"
    }
    return "跟随系统默认"
  case .builtInPreferred:
    if let builtIn = available.first(where: \.isBuiltIn) {
      return "优先内置（\(builtIn.name)）"
    }
    return "优先内置（当前回退系统默认）"
  case .deviceUID(let uid):
    if let matched = available.first(where: { $0.uid == uid }) {
      return matched.name
    }
    return "已断开（回退系统默认）"
  }
}

func availableAudioInputDevices() -> [AudioInputDevice] {
  var devicesAddr = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDevices,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )
  var dataSize: UInt32 = 0
  guard AudioObjectGetPropertyDataSize(
    AudioObjectID(kAudioObjectSystemObject), &devicesAddr, 0, nil, &dataSize
  ) == noErr, dataSize > 0 else {
    return []
  }

  let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
  var ids = [AudioDeviceID](repeating: 0, count: count)
  guard AudioObjectGetPropertyData(
    AudioObjectID(kAudioObjectSystemObject), &devicesAddr, 0, nil, &dataSize, &ids
  ) == noErr else {
    return []
  }

  let actualCount = min(count, Int(dataSize) / MemoryLayout<AudioDeviceID>.size)
  let defaultID = defaultSystemAudioInputDeviceID()
  var result: [AudioInputDevice] = []
  for id in ids.prefix(actualCount) {
    guard audioDeviceHasInputStreams(id),
          let uid = audioDeviceStringProperty(id, selector: kAudioDevicePropertyDeviceUID),
          !uid.isEmpty else { continue }
    let name = audioDeviceStringProperty(id, selector: kAudioObjectPropertyName) ?? uid
    let transport = audioDeviceTransportType(id)
    let isBuiltIn = transport == kAudioDeviceTransportTypeBuiltIn
    let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth
      || transport == kAudioDeviceTransportTypeBluetoothLE
    result.append(AudioInputDevice(
      id: id,
      uid: uid,
      name: name,
      isBuiltIn: isBuiltIn,
      isBluetooth: isBluetooth,
      isDefault: id == defaultID
    ))
  }
  return result.sorted { lhs, rhs in
    if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
    if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
  }
}

private func defaultSystemAudioInputDeviceID() -> AudioDeviceID {
  var addr = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultInputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )
  var deviceID: AudioDeviceID = 0
  var size = UInt32(MemoryLayout<AudioDeviceID>.size)
  guard AudioObjectGetPropertyData(
    AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID
  ) == noErr else {
    return 0
  }
  return deviceID
}

private func audioDeviceHasInputStreams(_ id: AudioDeviceID) -> Bool {
  var aliveAddr = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyDeviceIsAlive,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )
  var isAlive: UInt32 = 1
  var aliveSize = UInt32(MemoryLayout<UInt32>.size)
  if AudioObjectGetPropertyData(id, &aliveAddr, 0, nil, &aliveSize, &isAlive) == noErr && isAlive == 0 {
    return false
  }
  var addr = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyStreams,
    mScope: kAudioDevicePropertyScopeInput,
    mElement: kAudioObjectPropertyElementMain
  )
  var size: UInt32 = 0
  return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
}

private func audioDeviceStringProperty(_ id: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
  var addr = AudioObjectPropertyAddress(
    mSelector: selector,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )
  var value: Unmanaged<CFString>?
  var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
  guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr,
        let retained = value?.takeRetainedValue() else {
    return nil
  }
  return retained as String
}

private func audioDeviceTransportType(_ id: AudioDeviceID) -> UInt32 {
  var addr = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyTransportType,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )
  var transport: UInt32 = 0
  var size = UInt32(MemoryLayout<UInt32>.size)
  guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport) == noErr else {
    return 0
  }
  return transport
}
