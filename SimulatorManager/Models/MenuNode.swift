//
//  MenuNode.swift
//  SimulatorManager
//
//  Created by Nicolas Hiller on 04.09.26.
//

import Foundation

// MARK: - Action

/// One thing a menu row can do.
struct MenuActionItem {
    let title: String
    let perform: @MainActor () -> Void
}

// MARK: - Node

/// A single row of the menu, described as data rather than as a view.
///
/// A panel cannot borrow what `NSMenu` supplied for free. Arrow-key selection has to know the
/// ordered list of rows at the level currently on screen, and search has to know which rows exist
/// at all — neither is answerable while the menu exists only as view builders. Describing it as a
/// tree puts selection, drill-down and filtering on one structure instead of scattering them
/// across ten views, and keeps the views presentation-only.
struct MenuNode: Identifiable {
    enum Kind {
        /// A row that only performs its action.
        case action
        /// A row that opens a deeper level. It may still carry actions of its own: an app row's
        /// children are its folder actions, and those stay reachable with a modifier.
        case submenu([MenuNode])
        /// A non-interactive group label, such as "Recent Apps".
        case sectionHeader
        /// Non-interactive status text, such as "No apps installed".
        case informational
        case divider
    }

    /// Stable across rebuilds because it is derived from the thing the row represents — a device
    /// UDID, a bundle identifier — and never from a position in an array. Refreshing one device
    /// republishes the whole devices array, and selection must not jump because of it.
    let id: String
    let title: String
    let subtitle: String?
    let iconName: String?
    let isEnabled: Bool
    /// Erase Simulator, Reset All Simulators and the cleanup deletions. The panel guards these
    /// against being triggered by accident from the keyboard.
    let isDestructive: Bool
    /// What the row can do, primary action first. Empty for headers, informational rows, dividers,
    /// and for submenus that only group other rows.
    let actions: [MenuActionItem]
    /// Work to start when this submenu is opened. The cleanup scan is expensive and is deliberately
    /// deferred until the user asks for it, exactly as the `.task` on the old cleanup submenu did.
    let onEnter: (@MainActor () -> Void)?
    /// How long ago the app this row represents was installed, for app rows only.
    let age: AppInstallAge?
    private(set) var kind: Kind
    /// Which version of the thing behind the row its actions work on, for a row that keeps its
    /// identity while that is replaced. Nothing draws it, but a row on screen is only rebuilt when
    /// something about it differs, and one that is not keeps the actions of the version before.
    private(set) var revision: String?
    /// What VoiceOver reads instead of `title`, for a row whose title only makes sense next to the
    /// app and device its submenu hangs off — "Save Snapshot to Folder…" for every app otherwise.
    var accessibilityTitle: String?
}

// MARK: - Convenience

extension MenuNode.Kind {
    var isSectionHeader: Bool {
        if case .sectionHeader = self {
            return true
        }

        return false
    }

    var isDivider: Bool {
        if case .divider = self {
            return true
        }

        return false
    }
}

extension [MenuNode] {
    /// Drops separators that separate nothing, and headings with nothing under them.
    ///
    /// The tree is assembled from sections that each append their own divider, so a section that
    /// turns out to be empty — a simulator with no app groups — leaves a rule against the end of the
    /// menu, or two rules with an empty band between them. `NSMenu` collapsed those itself. A panel
    /// draws exactly what the tree says, so the tree has to say the right thing.
    func tidied() -> [MenuNode] {
        var tidied: [MenuNode] = []

        for node in self {
            if node.kind.isDivider {
                // A rule at the top separates nothing, and a second in a row is an empty band.
                guard let previous = tidied.last, !previous.kind.isDivider else {
                    continue
                }
            } else if node.kind.isSectionHeader, tidied.last?.kind.isSectionHeader == true {
                // Two headings running together means the first one's section was empty.
                tidied.removeLast()
            }

            tidied.append(node)
        }

        while let last = tidied.last, last.kind.isDivider || last.kind.isSectionHeader {
            tidied.removeLast()
        }

        return tidied
    }
}

extension MenuNode {
    var primaryAction: MenuActionItem? {
        actions.first
    }

    /// Reachable with a modifier without drilling into the row.
    var secondaryActions: [MenuActionItem] {
        Array(actions.dropFirst())
    }

    var children: [MenuNode] {
        guard case let .submenu(children) = kind else {
            return []
        }

        return children
    }

    /// Whether the keyboard may land on this row. Headers, informational text and dividers are
    /// skipped over entirely, and so are disabled rows — matching how `NSMenu` behaved.
    var isSelectable: Bool {
        guard isEnabled else {
            return false
        }

        switch kind {
        case .action, .submenu:
            return true
        case .sectionHeader, .informational, .divider:
            return false
        }
    }

    var isSubmenu: Bool {
        if case .submenu = kind {
            return true
        }

        return false
    }

    /// The same row, and everything below it, marked with the version its actions work on.
    func withRevision(_ revision: String) -> MenuNode {
        var node = self
        node.revision = revision

        if case let .submenu(children) = kind {
            node.kind = .submenu(children.map { $0.withRevision(revision) })
        }

        return node
    }
}

// MARK: - Accessibility

extension MenuNode {
    /// `NSMenu` announced its items for free. A panel row is a stack of `Text`s, so the label is
    /// assembled explicitly — and an app hit has to name its device, because "Documents Folder" is
    /// useless when the same app is installed on eight simulators.
    var accessibilityLabel: String {
        var components = [accessibilityTitle ?? title]

        if let subtitle {
            components.append(subtitle)
        }

        if let age {
            components.append(age.accessibilityDescription)
        }

        if isDestructive {
            components.append("destructive")
        }

        if !isEnabled {
            components.append("dimmed")
        }

        return components.joined(separator: ", ")
    }

    /// A confirmation the user cannot perceive is not a confirmation, so the pending state is
    /// announced rather than only tinted.
    func accessibilityHint(isAwaitingConfirmation: Bool) -> String {
        if isAwaitingConfirmation {
            return "Press Return again to confirm"
        }

        return isSubmenu ? "Opens a submenu" : ""
    }
}

// MARK: - Factories

extension MenuNode {
    static func action(
        id: String,
        title: String,
        subtitle: String? = nil,
        iconName: String? = nil,
        isEnabled: Bool = true,
        isDestructive: Bool = false,
        actions: [MenuActionItem]
    ) -> MenuNode {
        MenuNode(id: id,
                 title: title,
                 subtitle: subtitle,
                 iconName: iconName,
                 isEnabled: isEnabled,
                 isDestructive: isDestructive,
                 actions: actions,
                 onEnter: nil,
                 age: nil,
                 kind: Kind.action)
    }

    static func submenu(
        id: String,
        title: String,
        subtitle: String? = nil,
        iconName: String? = nil,
        isEnabled: Bool = true,
        actions: [MenuActionItem] = [],
        onEnter: (@MainActor () -> Void)? = nil,
        age: AppInstallAge? = nil,
        children: [MenuNode]
    ) -> MenuNode {
        MenuNode(id: id,
                 title: title,
                 subtitle: subtitle,
                 iconName: iconName,
                 isEnabled: isEnabled,
                 isDestructive: false,
                 actions: actions,
                 onEnter: onEnter,
                 age: age,
                 kind: Kind.submenu(children))
    }

    /// A row with exactly one action, which is almost every action row.
    static func action(
        id: String,
        title: String,
        isEnabled: Bool = true,
        isDestructive: Bool = false,
        perform: @escaping @MainActor () -> Void
    ) -> MenuNode {
        let action = MenuActionItem(title: title, perform: perform)

        return .action(id: id,
                       title: title,
                       isEnabled: isEnabled,
                       isDestructive: isDestructive,
                       actions: [action])
    }

    static func sectionHeader(id: String, title: String, iconName: String? = nil) -> MenuNode {
        MenuNode(id: id,
                 title: title,
                 subtitle: nil,
                 iconName: iconName,
                 isEnabled: true,
                 isDestructive: false,
                 actions: [],
                 onEnter: nil,
                 age: nil,
                 kind: Kind.sectionHeader)
    }

    static func informational(id: String, title: String) -> MenuNode {
        MenuNode(id: id,
                 title: title,
                 subtitle: nil,
                 iconName: nil,
                 isEnabled: true,
                 isDestructive: false,
                 actions: [],
                 onEnter: nil,
                 age: nil,
                 kind: Kind.informational)
    }

    static func divider(id: String) -> MenuNode {
        MenuNode(id: id,
                 title: "",
                 subtitle: nil,
                 iconName: nil,
                 isEnabled: false,
                 isDestructive: false,
                 actions: [],
                 onEnter: nil,
                 age: nil,
                 kind: Kind.divider)
    }

    /// Turns an action's fixed English title into an identifier component, so a row built from an
    /// action list still gets an identity derived from what it does rather than from its position.
    static func identifierComponent(from title: String) -> String {
        title
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
    }
}
