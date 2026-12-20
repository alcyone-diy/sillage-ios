//
//  MarineCoordinateMaskEditorSheetTests.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-12-20.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import Testing
@testable import Sillage

@MainActor
@Suite("MarineCoordinateMaskEditorSheet Tests")
struct MarineCoordinateMaskEditorSheetTests {

  @Test func digitKeysMapToEnterDigit() {
    for digit in 0...9 {
      let text = "\(digit)"
      let key = KeyEquivalent(Character(text))
      #expect(
        MarineCoordinateMaskEditorSheet.keyAction(key: key, characters: text, modifiers: []) == .enterDigit(digit)
      )
      // Shift-digit (e.g. AZERTY keyboard top row) must still enter the numeric digit.
      #expect(
        MarineCoordinateMaskEditorSheet.keyAction(key: key, characters: text, modifiers: .shift) == .enterDigit(digit)
      )
      // External numeric keypad events carry `.numericPad` modifier and must still enter the digit.
      #expect(
        MarineCoordinateMaskEditorSheet.keyAction(key: key, characters: text, modifiers: .numericPad) == .enterDigit(digit)
      )
    }
  }

  @Test func navigationAndEditingKeysMapCorrectly() {
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .delete, characters: "", modifiers: []) == .deleteBackward)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .leftArrow, characters: "", modifiers: []) == .moveLeft)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .rightArrow, characters: "", modifiers: []) == .moveRight)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .upArrow, characters: "", modifiers: []) == .focusAxis(.latitude))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .downArrow, characters: "", modifiers: []) == .focusAxis(.longitude))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .tab, characters: "\t", modifiers: []) == .switchAxis)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .return, characters: "\r", modifiers: []) == .confirm)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .return, characters: "\r", modifiers: .numericPad) == .confirm)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .escape, characters: "\u{1B}", modifiers: []) == .cancel)
  }

  @Test func clipboardShortcutsMapToCopyAndPaste() {
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("c"), characters: "c", modifiers: .command) == .copy)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("c"), characters: "C", modifiers: [.command, .capsLock]) == .copy)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("c"), characters: "", modifiers: .command) == .copy)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("v"), characters: "v", modifiers: .command) == .paste)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("v"), characters: "V", modifiers: [.command, .capsLock]) == .paste)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("v"), characters: "", modifiers: .command) == .paste)
  }

  @Test func onlyCursorNavigationAndDeletionAllowKeyRepeat() {
    #expect(CoordinateMaskKeyAction.deleteBackward.allowsKeyRepeat)
    #expect(CoordinateMaskKeyAction.moveLeft.allowsKeyRepeat)
    #expect(CoordinateMaskKeyAction.moveRight.allowsKeyRepeat)

    #expect(!CoordinateMaskKeyAction.enterDigit(5).allowsKeyRepeat)
    #expect(!CoordinateMaskKeyAction.focusAxis(.latitude).allowsKeyRepeat)
    #expect(!CoordinateMaskKeyAction.switchAxis.allowsKeyRepeat)
    #expect(!CoordinateMaskKeyAction.setHemisphere(.north).allowsKeyRepeat)
    #expect(!CoordinateMaskKeyAction.confirm.allowsKeyRepeat)
    #expect(!CoordinateMaskKeyAction.cancel.allowsKeyRepeat)
    #expect(!CoordinateMaskKeyAction.copy.allowsKeyRepeat)
    #expect(!CoordinateMaskKeyAction.paste.allowsKeyRepeat)
  }

  @Test func hemisphereKeysAcceptLowercaseUppercaseAndFrenchWest() {
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("n"), characters: "n", modifiers: []) == .setHemisphere(.north))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("N"), characters: "N", modifiers: .shift) == .setHemisphere(.north))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("s"), characters: "s", modifiers: []) == .setHemisphere(.south))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("S"), characters: "S", modifiers: .shift) == .setHemisphere(.south))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("e"), characters: "e", modifiers: []) == .setHemisphere(.east))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("E"), characters: "E", modifiers: .shift) == .setHemisphere(.east))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("w"), characters: "w", modifiers: []) == .setHemisphere(.west))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("W"), characters: "W", modifiers: .shift) == .setHemisphere(.west))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("o"), characters: "o", modifiers: []) == .setHemisphere(.west))
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("O"), characters: "O", modifiers: .shift) == .setHemisphere(.west))
  }

  @Test func modifierShortcutsAndUnrelatedCharactersAreIgnored() {
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("w"), characters: "w", modifiers: .command) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("c"), characters: "c", modifiers: [.command, .shift]) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("v"), characters: "v", modifiers: [.command, .option]) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("c"), characters: "c", modifiers: .control) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .escape, characters: "\u{1B}", modifiers: .command) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("1"), characters: "1", modifiers: .control) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("n"), characters: "n", modifiers: .option) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .return, characters: "\r", modifiers: .command) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .leftArrow, characters: "", modifiers: .option) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .delete, characters: "", modifiers: .control) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("x"), characters: "x", modifiers: []) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: .space, characters: " ", modifiers: []) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("a"), characters: "", modifiers: []) == nil)
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("1"), characters: "12", modifiers: []) == nil)
    // Non-ASCII digits must not be silently coerced.
    #expect(MarineCoordinateMaskEditorSheet.keyAction(key: KeyEquivalent("١"), characters: "١", modifiers: []) == nil)
  }

  @Test func cardIDsMatchSpecification() {
    #expect(MarineCoordinateMaskEditorSheet.cardID(for: .latitude) == "latCard")
    #expect(MarineCoordinateMaskEditorSheet.cardID(for: .longitude) == "lonCard")
  }
}
