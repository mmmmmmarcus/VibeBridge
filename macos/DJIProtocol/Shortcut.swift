import CoreGraphics

public struct Shortcut: Codable, Hashable, Sendable {
    public let key: CGKeyCode
    public let modifiers: UInt64

    public static let mask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
    public static let modifierKeys: [(CGKeyCode, CGEventFlags)] = [
        (59, .maskControl), (58, .maskAlternate), (56, .maskShift), (55, .maskCommand),
        (62, .maskControl), (61, .maskAlternate), (60, .maskShift), (54, .maskCommand), (63, .maskSecondaryFn),
    ]

    public init(_ key: CGKeyCode, _ flags: CGEventFlags = []) {
        self.key = key
        modifiers = flags.intersection(Self.mask).rawValue
    }

    public var flags: CGEventFlags { CGEventFlags(rawValue: modifiers) }
    public var standalone: CGEventFlags? { Self.modifierKeys.first { $0.0 == key }?.1 }

    public static func standard(_ gesture: TapAction) -> Shortcut {
        switch gesture {
        case .dictate: Shortcut(2, [.maskControl, .maskAlternate])  // D
        case .send: Shortcut(36)  // Return
        case .undo: Shortcut(6, .maskCommand)  // Z
        }
    }

    public var valid: Bool {
        guard key < 128, key != 57, flags.isSubset(of: Self.mask) else { return false }
        if standalone != nil { return flags.isEmpty }
        // Literal characters must not leak into the editor by a stray unmodified tap.
        let special: Set<UInt16> = [
            36, 48, 49, 51, 53, 64, 71, 76, 79, 80, 90, 96, 97, 98, 99, 100, 101,
            103, 105, 106, 107, 109, 111, 113, 114, 115, 116, 117, 118, 119,
            120, 121, 122, 123, 124, 125, 126,
        ]
        return !flags.isEmpty || special.contains(key)
    }

    public struct Stroke: Equatable, Sendable {
        public let key: CGKeyCode
        public let pressed: Bool
        public let flags: CGEventFlags
        public let modifier: Bool
    }

    /// A complete balanced key sequence. No retained down state between gestures.
    public var strokes: [Stroke] {
        guard valid else { return [] }
        if let standalone {
            return [
                Stroke(key: key, pressed: true, flags: standalone, modifier: true),
                Stroke(key: key, pressed: false, flags: [], modifier: true),
            ]
        }
        let chord = Self.modifierKeys.prefix(4).filter { flags.contains($0.1) }
        var pressed: CGEventFlags = []
        var result: [Stroke] = []
        for (code, flag) in chord {
            pressed.insert(flag)
            result.append(Stroke(key: code, pressed: true, flags: pressed, modifier: true))
        }
        result.append(Stroke(key: key, pressed: true, flags: flags, modifier: false))
        result.append(Stroke(key: key, pressed: false, flags: flags, modifier: false))
        for (code, flag) in chord.reversed() {
            pressed.remove(flag)
            result.append(Stroke(key: code, pressed: false, flags: pressed, modifier: true))
        }
        return result
    }
}

public struct Bindings: Equatable, Sendable {
    private var values: [TapAction: Shortcut]
    public init(_ defaults: [TapAction: Shortcut] = [:]) {
        var built: [TapAction: Shortcut] = [:]
        for g in TapAction.allCases { built[g] = defaults[g] ?? Shortcut.standard(g) }
        if built.values.allSatisfy(\.valid), Set(built.values).count == built.count {
            values = built
        } else {
            values = [:]
        }
    }

    public subscript(_ g: TapAction) -> Shortcut { values[g] ?? Shortcut.standard(g) }

    public mutating func assign(_ shortcut: Shortcut, to gesture: TapAction) -> Bool {
        guard shortcut.valid, !TapAction.allCases.contains(where: { $0 != gesture && self[$0] == shortcut }) else {
            return false
        }
        values[gesture] = shortcut
        return true
    }
    public var stored: [TapAction: Shortcut] {
        Dictionary(uniqueKeysWithValues: TapAction.allCases.map { ($0, self[$0]) })
    }
}
