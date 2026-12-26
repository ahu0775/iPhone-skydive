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
