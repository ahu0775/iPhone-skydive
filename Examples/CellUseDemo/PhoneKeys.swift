// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import DeviceHubCore

extension LiveKey {
    var phoneKey: DeviceKey {
        switch self {
        case .enter: .return
        case .backspace: .delete
        case .tab, .previousField: .tab
        case .escape: .escape
        case .space: .space
        case .left: .leftArrow
        case .right: .rightArrow
        case .up: .upArrow
        case .down: .downArrow
        case .selectAll: .character("a")
        }
    }

    var phoneModifiers: DeviceHubCore.KeyModifiers {
        switch self {
        case .previousField: [.shift]
        case .selectAll: [.command]
        default: []
        }
    }
}

extension LiveText.Stroke {
    var phoneCommand: DeviceCommand {
        switch self {
        case .character(let value): .keyTap(.character(value), modifiers:[])
        case .paste: .keyTap(.character("v"), modifiers:[.command])
        }
    }
}
