import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

public enum TextCompositionState: Sendable, Equatable {
    case unknown
    case composing
    case inactive
}

public struct FocusSnapshot: Sendable, Equatable {
    public let caretRect: CGRect?
    public let elementFrame: CGRect?
    public let hasTextSelection: Bool
    public let compositionState: TextCompositionState
    public let isEditableTextInput: Bool
    public let processIdentifier: pid_t?
    public let usesProcessFallback: Bool
    public let focusContextIdentifier: UInt64?

    public init(
        caretRect: CGRect?,
        elementFrame: CGRect?,
        hasTextSelection: Bool = false,
        compositionState: TextCompositionState = .unknown,
        isEditableTextInput: Bool = false,
        processIdentifier: pid_t? = nil,
        usesProcessFallback: Bool = false,
        focusContextIdentifier: UInt64? = nil
    ) {
        self.caretRect = caretRect
        self.elementFrame = elementFrame
        self.hasTextSelection = hasTextSelection
        self.compositionState = compositionState
        self.isEditableTextInput = isEditableTextInput
        self.processIdentifier = processIdentifier
        self.usesProcessFallback = usesProcessFallback
        self.focusContextIdentifier = focusContextIdentifier
    }
}

struct CandidateScanGate: Sendable {
    static func allowsScanning(
        compositionState: TextCompositionState,
        isEditableTextInput: Bool,
        hasCaret: Bool,
        allowsProcessFallback: Bool = false
    ) -> Bool {
        if allowsProcessFallback {
            return true
        }
        switch compositionState {
        case .composing:
            return true
        case .inactive, .unknown:
            return isEditableTextInput || hasCaret
        }
    }
}

enum FocusResolutionPolicy {
    static func resolve(
        direct directSnapshot: FocusSnapshot?,
        allowsProcessFallback: Bool,
        fallback: () -> FocusSnapshot?
    ) -> FocusSnapshot? {
        if let directSnapshot,
            !directSnapshot.hasTextSelection,
            CandidateScanGate.allowsScanning(
                compositionState: directSnapshot.compositionState,
                isEditableTextInput:
                    directSnapshot.isEditableTextInput,
                hasCaret: directSnapshot.caretRect != nil
            )
        {
            return directSnapshot
        }
        if allowsProcessFallback,
            !(directSnapshot?.hasTextSelection ?? false),
            let fallbackSnapshot = fallback()
        {
            return fallbackSnapshot
        }
        return directSnapshot
    }
}

public struct FocusMonitor: Sendable {
    public init() {}

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let options =
            [
                "AXTrustedCheckOptionPrompt": prompt
            ] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func requestAccessibility() {
        _ = isAccessibilityTrusted(prompt: true)
    }

    public static func isSecureInputEnabled() -> Bool {
        IsSecureEventInputEnabled()
    }

    public func focusedApplicationProcessIdentifier() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        return Self.focusedApplicationProcessIdentifier(from: system)
    }

    public func snapshot() -> FocusSnapshot? {
        snapshot(shouldAbort: { false })
    }

    public func snapshot(
        shouldAbort: @Sendable () -> Bool
    ) -> FocusSnapshot? {
        guard !shouldAbort() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        let ownProcessIdentifier =
            ProcessInfo.processInfo.processIdentifier
        guard !shouldAbort() else { return nil }
        guard
            Self.focusedApplicationProcessIdentifier(from: system)
                != ownProcessIdentifier
        else {
            return nil
        }
        guard !shouldAbort() else { return nil }
        guard let focused = Self.axAttribute(system, kAXFocusedUIElementAttribute) else {
            return nil
        }
        guard !shouldAbort() else { return nil }
        guard let element = AXValueReader.element(focused) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(element, 0.25)
        var processIdentifier: pid_t = 0
        if AXUIElementGetPid(element, &processIdentifier) != .success {
            processIdentifier = 0
        }
        guard processIdentifier != ownProcessIdentifier else {
            return nil
        }
        guard !shouldAbort() else { return nil }
        let selectedRange = Self.selectedRange(of: element)
        let markedRange = Self.markedRange(of: element)
        let compositionState = Self.compositionState(for: markedRange)
        let isEditableTextInput = Self.isEditableTextInput(
            role: Self.role(of: element),
            editable: Self.boolAttribute(
                Self.axAttribute(element, "AXEditable")
            )
        )
        let hasTextSelection = Self.isTextSelection(
            selectedRange,
            markedRange: markedRange
        )
        guard !shouldAbort() else { return nil }
        let frame = Self.elementFrame(of: element)
        guard !shouldAbort() else { return nil }
        let caret =
            hasTextSelection
            ? nil
            : CaretGeometryPolicy.preferredRange(
                selectedRange: selectedRange,
                markedRange: markedRange
            ).flatMap {
                Self.caretRect(
                    for: $0,
                    markedRange: markedRange,
                    in: element,
                    elementFrame: frame
                )
            }
        guard hasTextSelection || caret != nil || frame != nil else {
            return nil
        }
        return FocusSnapshot(
            caretRect: caret,
            elementFrame: frame,
            hasTextSelection: hasTextSelection,
            compositionState: compositionState,
            isEditableTextInput: isEditableTextInput,
            processIdentifier: processIdentifier > 0 ? processIdentifier : nil,
            focusContextIdentifier: UInt64(CFHash(element))
        )
    }

    public func processFallbackSnapshot() -> FocusSnapshot? {
        processFallbackSnapshot(shouldAbort: { false })
    }

    public func processFallbackSnapshot(
        shouldAbort: @Sendable () -> Bool
    ) -> FocusSnapshot? {
        guard !shouldAbort() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        let ownProcessIdentifier =
            ProcessInfo.processInfo.processIdentifier
        let processIdentifier: pid_t?
        guard !shouldAbort() else { return nil }
        if let focusedApplicationPID =
            Self.focusedApplicationProcessIdentifier(from: system)
        {
            processIdentifier = focusedApplicationPID
        } else {
            processIdentifier =
                NSWorkspace.shared.frontmostApplication?
                .processIdentifier
        }
        guard !shouldAbort() else { return nil }
        guard let processIdentifier,
            processIdentifier != ownProcessIdentifier
        else {
            return nil
        }
        return FocusSnapshot(
            caretRect: nil,
            elementFrame: nil,
            compositionState: .unknown,
            isEditableTextInput: false,
            processIdentifier: processIdentifier,
            usesProcessFallback: true
        )
    }

    private static func focusedApplicationProcessIdentifier(
        from system: AXUIElement
    ) -> pid_t? {
        guard
            let focusedApplication = axAttribute(
                system,
                kAXFocusedApplicationAttribute
            ),
            let application = AXValueReader.element(
                focusedApplication
            )
        else {
            return nil
        }
        var processIdentifier: pid_t = 0
        guard
            AXUIElementGetPid(application, &processIdentifier)
                == .success,
            processIdentifier > 0
        else {
            return nil
        }
        return processIdentifier
    }

    private static func axAttribute(_ element: AXUIElement, _ name: String) -> Any? {
        axAttributeReference(element, name)
    }

    private static func axAttributeReference(
        _ element: AXUIElement,
        _ name: String
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard result == .success else { return nil }
        return value
    }

    private static func rangeValue(_ value: Any?) -> NSRange? {
        guard let range = AXValueReader.range(value),
            range.location != NSNotFound
        else {
            return nil
        }
        return NSRange(location: range.location, length: max(0, range.length))
    }

    private static func selectedRange(of element: AXUIElement) -> NSRange? {
        rangeValue(axAttribute(element, kAXSelectedTextRangeAttribute))
    }

    private static func markedRange(of element: AXUIElement) -> NSRange? {
        rangeValue(
            axAttribute(
                element,
                "AXTextInputMarkedRange"
            )
        )
    }

    static func isTextSelection(
        _ selectedRange: NSRange?,
        markedRange: NSRange?
    ) -> Bool {
        guard let selectedRange, selectedRange.length > 0 else {
            return false
        }
        // IME composition also exposes a non-empty selected range. Only
        // selections outside the marked-text range are real user selections.
        guard let markedRange,
            markedRange.length > 0,
            selectedRange.location >= markedRange.location,
            NSMaxRange(selectedRange) <= NSMaxRange(markedRange)
        else {
            return true
        }
        return false
    }

    static func compositionState(
        for markedRange: NSRange?
    ) -> TextCompositionState {
        guard let markedRange else { return .unknown }
        return markedRange.length > 0 ? .composing : .inactive
    }

    static func isEditableTextInput(
        role: String?,
        editable: Bool?
    ) -> Bool {
        if editable == true {
            return true
        }
        guard let role else { return false }
        return [
            kAXTextFieldRole,
            kAXTextAreaRole,
            kAXComboBoxRole,
        ]
        .map { $0 as String }
        .contains(role)
    }

    private static func role(of element: AXUIElement) -> String? {
        axAttribute(element, kAXRoleAttribute) as? String
    }

    private static func boolAttribute(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func caretRect(
        for range: NSRange,
        markedRange: NSRange?,
        in element: AXUIElement,
        elementFrame: CGRect?
    ) -> CGRect? {
        let rangeBounds = bounds(for: range, in: element)
        let markerBounds =
            CaretGeometryPolicy.shouldReadMarker(
                rangeBounds: rangeBounds,
                rangeLength: range.length
            )
            ? textMarkerBounds(in: element)
            : nil
        if let caret = CaretGeometryPolicy.preferred(
            rangeBounds: rangeBounds,
            markerBounds: markerBounds,
            elementFrame: elementFrame
        ) {
            return caret
        }
        // Some web and Electron hosts expose marked text but no caret range.
        // A single-character rectangle provides the input line geometry
        // without reading or retaining any text content.
        guard
            let lastCharacterRange =
                CaretGeometryPolicy.lastMarkedCharacterRange(
                    markedRange
                )
        else {
            return nil
        }
        return CaretGeometryPolicy.caretFromTextBounds(
            bounds(for: lastCharacterRange, in: element),
            elementFrame: elementFrame
        )
    }

    private static func bounds(
        for range: NSRange,
        in element: AXUIElement
    ) -> CGRect? {
        var cfRange = CFRange(
            location: range.location,
            length: range.length
        )
        guard let axRange = AXValueCreate(.cfRange, &cfRange) else {
            return nil
        }
        var value: CFTypeRef?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            axRange,
            &value
        )
        return result == .success
            ? AXValueReader.rect(value)
            : nil
    }

    private static func textMarkerBounds(
        in element: AXUIElement
    ) -> CGRect? {
        guard
            let markerRange = axAttributeReference(
                element,
                kAXSelectedTextMarkerRangeAttribute as String
            )
        else {
            return nil
        }
        guard CFGetTypeID(markerRange) == AXTextMarkerRangeGetTypeID()
        else {
            return nil
        }
        var value: CFTypeRef?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForTextMarkerRangeParameterizedAttribute
                as CFString,
            markerRange,
            &value
        )
        guard result == .success else {
            return nil
        }
        return AXValueReader.rect(value)
    }

    private static func elementFrame(of element: AXUIElement) -> CGRect? {
        if let rect = AXValueReader.rect(axAttribute(element, "AXFrame")) {
            return rect
        }

        guard let positionValue = axAttribute(element, kAXPositionAttribute),
            let sizeValue = axAttribute(element, kAXSizeAttribute),
            let point = AXValueReader.point(positionValue),
            let size = AXValueReader.size(sizeValue)
        else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }
}
