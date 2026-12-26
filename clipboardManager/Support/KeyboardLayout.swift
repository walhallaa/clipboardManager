//
//  KeyboardLayout.swift
//  clipboardManager
//
//  Resolves the physical key that produces a character under the current
//  keyboard layout, so simulated ⌘V works on AZERTY/Dvorak/Turkish-F layouts too.
//

import AppKit
import Carbon
import Foundation

enum KeyboardLayout {
    static let escape: UInt16 = 0x35
    static let returnKey: UInt16 = 0x24
    static let keypadEnter: UInt16 = 0x4C
    static let tab: UInt16 = 0x30
    static let space: UInt16 = 0x31
    static let delete: UInt16 = 0x33
    static let forwardDelete: UInt16 = 0x75
    static let leftArrow: UInt16 = 0x7B
    static let rightArrow: UInt16 = 0x7C
    static let downArrow: UInt16 = 0x7D
    static let upArrow: UInt16 = 0x7E
    static let home: UInt16 = 0x73
    static let end: UInt16 = 0x77

    /// The two keys right of P on an ANSI board. They print `[` and `]` on US
    /// layouts and something else almost everywhere else — `ğ`/`ü` on Turkish,
    /// `ü`/`+` on German — so scope switching has to match the position rather
    /// than the character, or it silently does nothing outside the US.
    static let leftBracket: UInt16 = 0x21
    static let rightBracket: UInt16 = 0x1E

    /// The key that prints `,` on a US board. Turkish-Q prints `ö` there and
    /// moves the comma to 0x2A, which is why ⌘, needs resolving rather than
    /// hard-coding: AppKit labels a menu key equivalent by *position*, so a
    /// literal "," renders as ⌘Ö while firing on a different key entirely.
    static let ansiComma: UInt16 = 0x2B

    /// The character the settings shortcut should show, and fire on, under the
    /// current layout. Both come from here so they cannot disagree.
    static var settingsKeyCharacter: Character {
        guard let text = character(for: ansiComma), let first = text.first else { return "," }
        return first
    }

    /// The previous/next folder chord as the current layout prints it: the two
    /// keys right of P, which are `[ ]` on US layouts but `Ğ Ü` on Turkish Q.
    /// Matching is by key position, so the label must follow the layout too.
    static var scopeKeysLabel: String {
        "⌘\(displayName(for: leftBracket)) \(displayName(for: rightBracket))"
    }

    static let modifierKeyCodes: Set<UInt16> = [0x37, 0x36, 0x38, 0x3C, 0x3A, 0x3D, 0x3B, 0x3E, 0x39, 0x3F]

    private static let specialNames: [UInt16: String] = [
        escape: "⎋", returnKey: "↩", keypadEnter: "⌤", tab: "⇥", space: "Space", delete: "⌫",
        forwardDelete: "⌦", leftArrow: "←", rightArrow: "→", downArrow: "↓", upArrow: "↑",
        home: "↖", end: "↘", 0x74: "⇞", 0x79: "⇟",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7",
        0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
    ]

    static func displayName(for keyCode: UInt16) -> String {
        if let special = specialNames[keyCode] { return special }
        return character(for: keyCode)?.uppercased() ?? "?"
    }

    static func character(for keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = unsafeBitCast(layoutPointer, to: CFData.self) as Data
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layoutData.withUnsafeBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return -1 }
            return UCKeyTranslate(
                base.assumingMemoryBound(to: UCKeyboardLayout.self),
                keyCode,
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                UInt32(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                chars.count,
                &length,
                &chars
            )
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }

    /// Finds the key code that produces `character` (case-insensitive) on the current layout.
    static func keyCode(for character: String) -> UInt16? {
        let target = character.lowercased()
        for code in UInt16(0)..<128 where Self.character(for: code)?.lowercased() == target {
            return code
        }
        return nil
    }
}

extension NSEvent {
    /// The key to match shortcuts against. Layouts that don't print Latin letters
    /// (Cyrillic, Greek) or plain digits (French, Czech) fall back to the key's
    /// position, the way the system's own shortcuts do.
    var shortcutKey: String? {
        guard let characters = charactersIgnoringModifiers?.lowercased(), characters.count == 1 else { return nil }
        if characters.first?.isNumber == true { return characters }
        if let digit = Self.ansiDigits[keyCode] { return digit }
        if characters.first?.isASCII == false, let letter = Self.ansiLetters[keyCode] { return letter }
        return characters
    }

    private static let ansiDigits: [UInt16: String] = [
        0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9", 0x1D: "0",
    ]
    private static let ansiLetters: [UInt16: String] = [
        0x00: "a", 0x0B: "b", 0x08: "c", 0x02: "d", 0x0E: "e", 0x03: "f", 0x05: "g", 0x04: "h", 0x22: "i", 0x26: "j",
        0x28: "k", 0x25: "l", 0x2E: "m", 0x2D: "n", 0x1F: "o", 0x23: "p", 0x0C: "q", 0x0F: "r", 0x01: "s", 0x11: "t",
        0x20: "u", 0x09: "v", 0x0D: "w", 0x07: "x", 0x10: "y", 0x06: "z",
    ]
}
