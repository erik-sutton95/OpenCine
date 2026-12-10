#if targetEnvironment(macCatalyst)
    import Foundation
    import Observation
    import OpenCineDesktopKit
    import UIKit
    import os

    /// What the dock last said the tab bar shows. Every module draws the same tabs; the dock owns them.
    @available(macCatalyst 17.0, *)
    @MainActor @Observable
    final class DesktopTabBarModel {
        var tabs: [DockTab] = []
        var selectedID: String?
        var notice: DockNotice?
        @ObservationIgnored var onSelect: (String) -> Void = { _ in }
    }

    /// Puts the toolbar in each window scene's title bar as a unified toolbar: one native item per
    /// camera tab leads, a flexible space follows (empty toolbar space drags the window, as in any
    /// Mac window), then Media and Settings, and the notice trails while there is one. The take
    /// (STBY or REC and the timecode) is drawn in the picture's top corner by the monitor, as on a
    /// phone or tablet. The system lays the items out after the window buttons.
    ///
    /// Every item is a native toolbar item with a target and action. A tab is plain text; the
    /// selected tab alone is bordered, one soft pill, so no glass surrounds the group. Hosted
    /// SwiftUI views (`NSUIViewToolbarItem`) drew but took no clicks on Mac Catalyst, unbordered or
    /// bordered (spec 2026-11-26, section 1).
    @available(macCatalyst 17.0, *)
    @MainActor
    final class DesktopTabToolbar: NSObject, NSToolbarDelegate {
        private static let identifier = "com.opencapture.opencine.tabs"
        private static let tabPrefix = "com.opencapture.opencine.tabs.tab."
        private static let mediaItem = NSToolbarItem.Identifier("com.opencapture.opencine.tabs.media")
        private static let settingsItem = NSToolbarItem.Identifier("com.opencapture.opencine.tabs.settings")
        private static let noticeItem = NSToolbarItem.Identifier("com.opencapture.opencine.tabs.notice")

        private static func tabItem(_ index: Int) -> NSToolbarItem.Identifier {
            .init(tabPrefix + String(index))
        }

        private static func tabIndex(_ identifier: NSToolbarItem.Identifier) -> Int? {
            guard identifier.rawValue.hasPrefix(tabPrefix) else { return nil }
            return Int(identifier.rawValue.dropFirst(tabPrefix.count))
        }

        private let model: DesktopTabBarModel
        private let commands: DesktopCommands
        private var toolbars: [ObjectIdentifier: NSToolbar] = [:]
        /// The Media and Settings buttons, to keep their state with the registered actions.
        private var buttons: [NSToolbarItem] = []
        /// The title each tab item was made with (an item's own title can read back normalised).
        private var configuredTitles: [ObjectIdentifier: String] = [:]

        init(model: DesktopTabBarModel, commands: DesktopCommands) {
            self.model = model
            self.commands = commands
        }

        /// Installs the bar on every connected window scene that does not have it yet. Cheap enough
        /// to call on a timer, which also puts it back if a scene update replaced the toolbar.
        func installOnConnectedScenes() {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            // Forget scenes that are gone, with their toolbars.
            let connected = Set(scenes.map(ObjectIdentifier.init))
            toolbars = toolbars.filter { connected.contains($0.key) }
            for scene in scenes { install(on: scene) }
            syncTabs()
            refreshButtons()
            syncNotice()
        }

        /// One item per tab at the leading edge, in the dock's order; only what changed is set, as
        /// this runs on a timer.
        private func syncTabs() {
            let tabs = model.tabs
            let selected = tabs.firstIndex { $0.id == model.selectedID }
            for toolbar in toolbars.values {
                var count = toolbar.items.prefix { Self.tabIndex($0.itemIdentifier) != nil }.count
                while count < tabs.count {
                    toolbar.insertItem(withItemIdentifier: Self.tabItem(count), at: count)
                    count += 1
                }
                while count > tabs.count {
                    count -= 1
                    toolbar.removeItem(at: count)
                }
                for index in 0..<tabs.count {
                    // An item is measured when it is made: a new title takes a new item.
                    let current = configuredTitles[ObjectIdentifier(toolbar.items[index])]
                    if current != DesktopTabTitle.title(for: tabs[index]) {
                        configuredTitles[ObjectIdentifier(toolbar.items[index])] = nil
                        toolbar.removeItem(at: index)
                        toolbar.insertItem(withItemIdentifier: Self.tabItem(index), at: index)
                    }
                    let item = toolbar.items[index]
                    if item.isBordered != (index == selected) { item.isBordered = index == selected }
                }
            }
        }

        /// A tab's title, label, help and pill, set before the toolbar first measures the item.
        private func configure(_ item: NSToolbarItem, tab index: Int) {
            guard index < model.tabs.count else { return }
            let tab = model.tabs[index]
            let title = DesktopTabTitle.title(for: tab)
            item.title = title
            configuredTitles[ObjectIdentifier(item)] = title
            item.label = tab.displayName
            item.toolTip = DesktopTabTitle.help(for: tab)
            item.isBordered = tab.id == model.selectedID
            Self.fitWidth(item, to: title)
        }

        /// An unbordered item takes an icon's slot (about 32 points, which wrapped "Nikon Z" mid-word)
        /// unless it is told its size: the item's minimum and maximum size (AppKit's own, which Mac
        /// Catalyst leaves out of its headers) fit the title at the toolbar's 13 point system font.
        private static func fitWidth(_ item: NSToolbarItem, to title: String) {
            let font = UIFont.systemFont(ofSize: 13, weight: .regular)
            let width = ceil((title as NSString).size(withAttributes: [.font: font]).width) + 20
            let size = CGSize(width: width, height: 28)
            typealias SetSize = @convention(c) (AnyObject, Selector, CGSize) -> Void
            for name in ["setMinSize:", "setMaxSize:"] {
                let selector = NSSelectorFromString(name)
                guard item.responds(to: selector) else {
                    DesktopTabToolbar.log.notice("tab item does not take \(name, privacy: .public)")
                    continue
                }
                unsafeBitCast(item.method(for: selector), to: SetSize.self)(item, selector, size)
            }
        }

        static let log = Logger(subsystem: "com.opencapture.opencine", category: "tabs-toolbar")

        @objc private func selectTab(_ sender: NSToolbarItem) {
            guard let index = Self.tabIndex(sender.itemIdentifier), index < model.tabs.count else { return }
            model.onSelect(model.tabs[index].id)
        }

        @objc private func openNotice(_ sender: Any?) {
            if model.notice?.opensDriverSettings == true {
                UIApplication.shared.open(DockNotice.driverSettingsURL)
            }
        }

        /// The notice takes a place in the title bar only while there is one, so Media and Settings
        /// otherwise sit at the trailing edge. A notice about the driver opens its settings.
        private func syncNotice() {
            let notice = model.notice.flatMap { $0.text.isEmpty ? nil : $0 }
            for toolbar in toolbars.values {
                let index = toolbar.items.firstIndex { $0.itemIdentifier == Self.noticeItem }
                if notice != nil, index == nil {
                    toolbar.insertItem(withItemIdentifier: Self.noticeItem, at: toolbar.items.count)
                } else if notice == nil, let index {
                    toolbar.removeItem(at: index)
                }
                guard let notice, let item = toolbar.items.first(where: { $0.itemIdentifier == Self.noticeItem })
                else { continue }
                if item.title != notice.text { item.title = notice.text; item.label = notice.text }
                let opens = notice.opensDriverSettings
                if item.isEnabled != opens { item.isEnabled = opens }
                let help = opens
                    ? "Opens System Settings. Turn on OpenCine Camera under Camera Extensions." : notice.text
                if item.toolTip != help { item.toolTip = help }
            }
        }

        private func install(on scene: UIWindowScene) {
            guard let titlebar = scene.titlebar else { return }
            let key = ObjectIdentifier(scene)
            if let toolbar = toolbars[key], titlebar.toolbar === toolbar { return }
            let toolbar = toolbars[key] ?? NSToolbar(identifier: Self.identifier)
            toolbar.delegate = self
            toolbar.allowsUserCustomization = false
            toolbar.displayMode = .iconOnly
            toolbars[key] = toolbar
            titlebar.titleVisibility = .hidden
            titlebar.toolbarStyle = .unified
            titlebar.toolbar = toolbar
        }

        /// An item whose action the monitor has not registered is disabled; the icons follow the
        /// monitor's.
        private func refreshButtons() {
            buttons.removeAll { $0.toolbar == nil }
            for item in buttons {
                let settings = item.itemIdentifier == Self.settingsItem
                let enabled = settings ? commands.openSettings != nil : commands.openMedia != nil
                if item.isEnabled != enabled { item.isEnabled = enabled }
                let image = Self.image(settings: settings, commands: commands)
                if item.image !== image { item.image = image }
            }
        }

        private static func image(settings: Bool, commands: DesktopCommands) -> UIImage? {
            (settings ? commands.settingsIcon : commands.mediaIcon)
                ?? UIImage(systemName: settings ? "gearshape" : "film")
        }

        @objc private func openMedia(_ sender: Any?) { commands.openMedia?() }
        @objc private func openSettings(_ sender: Any?) { commands.openSettings?() }

        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            (0..<model.tabs.count).map(Self.tabItem) + [.flexibleSpace, Self.mediaItem, Self.settingsItem]
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            // Tabs come and go with the dock's modules; a few spare places cover any set.
            (0..<max(model.tabs.count, 8)).map(Self.tabItem)
                + [.flexibleSpace, Self.mediaItem, Self.settingsItem, Self.noticeItem]
        }

        func toolbar(
            _ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
            willBeInsertedIntoToolbar flag: Bool
        ) -> NSToolbarItem? {
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.autovalidates = false
            item.target = self
            if let index = Self.tabIndex(itemIdentifier) {
                item.action = #selector(selectTab(_:))
                configure(item, tab: index)
                return item
            }
            switch itemIdentifier {
            case Self.noticeItem:
                item.isBordered = false
                item.action = #selector(openNotice(_:))
                return item
            case Self.mediaItem, Self.settingsItem:
                // Real toolbar buttons: the whole item is the click target.
                let settings = itemIdentifier == Self.settingsItem
                item.label = settings ? "Settings" : "Media"
                item.toolTip = settings ? "Camera settings (\u{2318},)" : "Media (\u{21E7}\u{2318}M)"
                item.image = Self.image(settings: settings, commands: commands)
                item.isBordered = true
                // Enabled follows the registered actions, not the responder chain.
                item.action = settings ? #selector(openSettings(_:)) : #selector(openMedia(_:))
                item.isEnabled = settings ? commands.openSettings != nil : commands.openMedia != nil
                buttons.append(item)
                return item
            default: return nil
            }
        }
    }
#endif
