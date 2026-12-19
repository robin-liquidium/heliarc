import AppKit
import CoreServices
import HeliarcCore

struct HeliumSnapshot {
    let windowID: String
    let activeTabID: String?
    let tabs: [BrowserTab]
    let tabIndices: [String: Int]
    let openWindowIDs: Set<String>
}

struct HeliumTabIdentity: Equatable {
    let id: String
    let url: String
}

struct HeliumWindowActivity {
    let windowID: String
    let activeTab: HeliumTabIdentity
    let tabIDs: [String]
    let openWindowIDs: Set<String>
}

enum HeliumBridgeError: LocalizedError {
    case notRunning
    case noWindow
    case malformedReply
    case automationDenied
    case appleEvent(OSStatus)

    var errorDescription: String? {
        switch self {
        case .notRunning: return "Open Helium to verify Automation access"
        case .noWindow: return "Open a Helium window to verify Automation access"
        case .malformedReply: return "Helium returned an unexpected reply"
        case .automationDenied: return "Enable Helium under System Settings → Privacy & Security → Automation → Heliarc."
        case .appleEvent(let status): return "Helium Automation access failed (\(status))"
        }
    }
}

/// Talks to Helium directly via Mach Apple Events (`AESendMessage`) — zero AppleScript
/// compilation, zero `AppleScript.component` / OSA heap, and sub-10ms round-trip latency.
final class HeliumBridge {
    static let bundleID = "net.imput.helium"
    private let queue = DispatchQueue(label: "build.robin.heliarc.apple-events", qos: .userInteractive)

    // Four-character Apple Event codes from Helium's Chromium Scripting Definition (.sdef).
    private static let classWindow: OSType = 0x6377_696E      // 'cwin'
    private static let classTab: OSType = 0x4372_5462         // 'CrTb'
    private static let propID: OSType = 0x4944_2020           // 'ID  '
    private static let propBounds: OSType = 0x7062_6E64       // 'pbnd'
    private static let propActiveTab: OSType = 0x6163_5461    // 'acTa'
    private static let propActiveTabIndex: OSType = 0x6163_5449 // 'acTI'
    private static let propTitle: OSType = 0x706E_616D        // 'pnam'
    private static let propURL: OSType = 0x5552_4C20          // 'URL '
    private static let propAll: OSType = 0x7041_4C4C          // 'pALL'

    private static let allOrdinal: NSAppleEventDescriptor = {
        var value = OSType(kAEAll)
        return NSAppleEventDescriptor(
            descriptorType: typeAbsoluteOrdinal,
            bytes: &value,
            length: MemoryLayout<OSType>.size
        )!
    }()

    private static let allWindowsPropertiesSpecifier: NSAppleEventDescriptor = {
        let allWindows = objectSpecifier(
            desiredClass: classWindow,
            container: .null(),
            keyForm: OSType(formAbsolutePosition),
            keyData: allOrdinal
        )
        return propertySpecifier(propAll, of: allWindows)
    }()

    private struct WindowLookup {
        let target: NSAppleEventDescriptor
        let frontmostID: String
        let activeTabIndex: Int
        let openIDs: Set<String>
    }

    // Activity tracking reads the active tab and current tab IDs so newly opened
    // background tabs are detected without fetching every tab's title and URL.
    func windowActivity(completion: @escaping (Result<HeliumWindowActivity, Error>) -> Void) {
        queue.async {
            autoreleasepool {
                let lookup: WindowLookup
                switch self.browserWindowLookup() {
                case .success(let result): lookup = result
                case .failure(let error):
                    completion(.failure(error))
                    return
                }
                let winSpec = Self.windowSpecifier(id: lookup.frontmostID)
                let allTabs = Self.allTabsSpecifier(in: winSpec)

                // Read active tab ID and URL atomically from a single active-tab record so a
                // concurrent tab switch or reorder cannot pair one tab's ID with another's URL.
                let activeTabSpec = Self.propertySpecifier(Self.propActiveTab, of: winSpec)
                let activeTabPropsSpec = Self.propertySpecifier(Self.propAll, of: activeTabSpec)
                let activeTab: HeliumTabIdentity
                switch self.sendGet(activeTabPropsSpec, to: lookup.target) {
                case .success(let record):
                    guard let id = Self.stringValue(of: record.paramDescriptor(forKeyword: AEKeyword(Self.propID))),
                          !id.isEmpty else {
                        completion(.failure(HeliumBridgeError.noWindow))
                        return
                    }
                    let url = Self.stringValue(of: record.paramDescriptor(forKeyword: AEKeyword(Self.propURL))) ?? ""
                    activeTab = HeliumTabIdentity(id: id, url: url)
                case .failure(let error):
                    completion(.failure(error))
                    return
                }

                // All-tab IDs are fetched strictly for membership / background-tab detection.
                let tabIDsResult = self.sendGet(
                    Self.propertySpecifier(Self.propID, of: allTabs),
                    to: lookup.target
                )
                let tabIDs: [String]
                switch tabIDsResult {
                case .success(let descriptor): tabIDs = self.parseStringList(descriptor)
                case .failure(let error):
                    completion(.failure(error))
                    return
                }
                guard !tabIDs.isEmpty else {
                    completion(.failure(HeliumBridgeError.noWindow))
                    return
                }

                completion(.success(HeliumWindowActivity(
                    windowID: lookup.frontmostID,
                    activeTab: activeTab,
                    tabIDs: tabIDs,
                    openWindowIDs: lookup.openIDs
                )))
            }
        }
    }

    func snapshot(completion: @escaping (Result<HeliumSnapshot, Error>) -> Void) {
        queue.async {
            autoreleasepool {
                let lookup: WindowLookup
                switch self.browserWindowLookup() {
                case .success(let result): lookup = result
                case .failure(let error):
                    completion(.failure(error))
                    return
                }
                let winSpec = Self.windowSpecifier(id: lookup.frontmostID)
                let allTabs = Self.allTabsSpecifier(in: winSpec)
                let tabPropsSpec = Self.propertySpecifier(Self.propAll, of: allTabs)

                switch self.sendGet(tabPropsSpec, to: lookup.target) {
                case .failure(let error):
                    completion(.failure(error))
                case .success(let reply):
                    let records = Self.unpackRecordList(reply)
                    var tabs: [BrowserTab] = []
                    tabs.reserveCapacity(records.count)
                    var indices: [String: Int] = [:]
                    indices.reserveCapacity(records.count)
                    var slotActiveID: String?
                    for (offset, record) in records.enumerated() {
                        guard let id = Self.stringValue(of: record.paramDescriptor(forKeyword: AEKeyword(Self.propID))),
                              !id.isEmpty else { continue }
                        let title = Self.stringValue(of: record.paramDescriptor(forKeyword: AEKeyword(Self.propTitle))) ?? ""
                        let url = Self.stringValue(of: record.paramDescriptor(forKeyword: AEKeyword(Self.propURL))) ?? ""
                        tabs.append(BrowserTab(id: id, title: title, url: url))
                        let slot = offset + 1
                        indices[id] = slot
                        if slot == lookup.activeTabIndex {
                            slotActiveID = id
                        }
                    }
                    // Verify active tab identity directly so concurrent switches or skipped slots cannot misidentify it.
                    let activeTabSpec = Self.propertySpecifier(Self.propActiveTab, of: winSpec)
                    let activeID: String?
                    if case .success(let desc) = self.sendGet(Self.propertySpecifier(Self.propID, of: activeTabSpec), to: lookup.target),
                       let liveActiveID = Self.stringValue(of: desc),
                       indices[liveActiveID] != nil {
                        activeID = liveActiveID
                    } else {
                        activeID = slotActiveID
                    }
                    completion(.success(HeliumSnapshot(
                        windowID: lookup.frontmostID,
                        activeTabID: activeID,
                        tabs: tabs,
                        tabIndices: indices,
                        openWindowIDs: lookup.openIDs
                    )))
                }
            }
        }
    }

    func activate(
        windowID: String,
        tabID: String,
        hintIndex: Int? = nil,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard Int64(windowID) != nil, Int64(tabID) != nil else {
            completion(.failure(HeliumBridgeError.malformedReply))
            return
        }
        queue.async {
            autoreleasepool {
                guard let target = self.heliumTarget() else {
                    completion(.failure(HeliumBridgeError.notRunning))
                    return
                }
                let winSpec = Self.windowSpecifier(id: windowID)
                var resolvedIndex: Int?

                // Fast path: verify the 1-based tab index captured at snapshot time (~0.4ms).
                if let hintIndex, hintIndex >= 1 {
                    let tabSpec = Self.tabSpecifier(index: hintIndex, in: winSpec)
                    if case .success(let desc) = self.sendGet(Self.propertySpecifier(Self.propID, of: tabSpec), to: target),
                       Self.stringValue(of: desc) == tabID {
                        resolvedIndex = hintIndex
                    }
                }

                // Fallback: tabs shifted while the switcher was open; scan IDs only (no titles/URLs).
                if resolvedIndex == nil {
                    let allTabs = Self.allTabsSpecifier(in: winSpec)
                    switch self.sendGet(Self.propertySpecifier(Self.propID, of: allTabs), to: target) {
                    case .success(let desc):
                        let ids = self.parseStringList(desc)
                        if let found = ids.firstIndex(of: tabID) {
                            resolvedIndex = found + 1
                        }
                    case .failure(let error):
                        completion(.failure(error))
                        return
                    }
                }

                guard let tabIndex = resolvedIndex else {
                    completion(.failure(HeliumBridgeError.malformedReply))
                    return
                }

                let activeIdxSpec = Self.propertySpecifier(Self.propActiveTabIndex, of: winSpec)
                let result = self.sendSet(
                    activeIdxSpec,
                    value: NSAppleEventDescriptor(int32: Int32(tabIndex)),
                    to: target
                )
                completion(result)
            }
        }
    }

    /// Picks the frontmost non-floating browser window using a single Apple Event + screen window list.
    private func browserWindowLookup() -> Result<WindowLookup, Error> {
        guard let target = heliumTarget() else {
            return .failure(HeliumBridgeError.notRunning)
        }
        return sendGet(Self.allWindowsPropertiesSpecifier, to: target).flatMap { reply in
            let records = Self.unpackRecordList(reply)
            guard !records.isEmpty else { return .failure(HeliumBridgeError.noWindow) }

            var ids: [String] = []
            var bounds: [[Int]] = []
            var activeIndices: [Int] = []
            ids.reserveCapacity(records.count)
            bounds.reserveCapacity(records.count)
            activeIndices.reserveCapacity(records.count)

            for record in records {
                guard let id = Self.stringValue(of: record.paramDescriptor(forKeyword: AEKeyword(Self.propID))),
                      Int64(id) != nil,
                      let rect = Self.parseBounds(record.paramDescriptor(forKeyword: AEKeyword(Self.propBounds))) else {
                    continue
                }
                let activeIdx = Int(record.paramDescriptor(forKeyword: AEKeyword(Self.propActiveTabIndex))?.int32Value ?? 0)
                ids.append(id)
                bounds.append(rect)
                activeIndices.append(activeIdx)
            }

            guard let index = HeliumWindowSelection.browserWindowIndex(
                appleScriptBounds: bounds,
                screen: heliumScreenWindows()
            ) else {
                return .failure(HeliumBridgeError.noWindow)
            }
            return .success(WindowLookup(
                target: target,
                frontmostID: ids[index],
                activeTabIndex: activeIndices[index],
                openIDs: Set(ids)
            ))
        }
    }

    private func heliumTarget() -> NSAppleEventDescriptor? {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == Self.bundleID && !$0.isTerminated
        }) else { return nil }
        return NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
    }

    private func sendGet(
        _ directObject: NSAppleEventDescriptor,
        to target: NSAppleEventDescriptor
    ) -> Result<NSAppleEventDescriptor, Error> {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kAECoreSuite),
            eventID: AEEventID(kAEGetData),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(directObject, forKeyword: AEKeyword(keyDirectObject))
        return send(event).flatMap { reply in
            guard let direct = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else {
                return .failure(HeliumBridgeError.malformedReply)
            }
            return .success(direct)
        }
    }

    private func sendSet(
        _ directObject: NSAppleEventDescriptor,
        value: NSAppleEventDescriptor,
        to target: NSAppleEventDescriptor
    ) -> Result<Void, Error> {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kAECoreSuite),
            eventID: AEEventID(kAESetData),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(directObject, forKeyword: AEKeyword(keyDirectObject))
        event.setParam(value, forKeyword: AEKeyword(keyAEData))
        return send(event).map { _ in () }
    }

    private func send(_ event: NSAppleEventDescriptor) -> Result<NSAppleEventDescriptor, Error> {
        var reply = AppleEvent()
        AEInitializeDesc(&reply)
        // AESendMessage timeout is in 1/60s ticks: 300 ticks == 5 seconds.
        let status = AESendMessage(event.aeDesc, &reply, AESendMode(kAEWaitReply), 300)
        if status != noErr {
            AEDisposeDesc(&reply)
            return .failure(Self.mapError(status))
        }
        let replyDescriptor = NSAppleEventDescriptor(aeDescNoCopy: &reply)
        if let errNum = replyDescriptor.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value,
           errNum != 0 {
            return .failure(Self.mapError(OSStatus(errNum)))
        }
        return .success(replyDescriptor)
    }

    private static func mapError(_ status: OSStatus) -> Error {
        switch Int(status) {
        case -1743: return HeliumBridgeError.automationDenied
        case -600: return HeliumBridgeError.notRunning
        case -1728: return HeliumBridgeError.noWindow
        default: return HeliumBridgeError.appleEvent(status)
        }
    }

    private static func objectSpecifier(
        desiredClass: OSType,
        container: NSAppleEventDescriptor,
        keyForm: OSType,
        keyData: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: desiredClass), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: keyForm), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(keyData, forKeyword: AEKeyword(keyAEKeyData))
        return record.coerce(toDescriptorType: typeObjectSpecifier) ?? record
    }

    private static func propertySpecifier(
        _ propertyCode: OSType,
        of container: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        objectSpecifier(
            desiredClass: OSType(cProperty),
            container: container,
            keyForm: OSType(formPropertyID),
            keyData: NSAppleEventDescriptor(typeCode: propertyCode)
        )
    }

    private static func windowSpecifier(id: String) -> NSAppleEventDescriptor {
        objectSpecifier(
            desiredClass: classWindow,
            container: .null(),
            keyForm: OSType(formUniqueID),
            keyData: NSAppleEventDescriptor(string: id)
        )
    }

    private static func allTabsSpecifier(in window: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        objectSpecifier(
            desiredClass: classTab,
            container: window,
            keyForm: OSType(formAbsolutePosition),
            keyData: allOrdinal
        )
    }

    private static func tabSpecifier(index: Int, in window: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        objectSpecifier(
            desiredClass: classTab,
            container: window,
            keyForm: OSType(formAbsolutePosition),
            keyData: NSAppleEventDescriptor(int32: Int32(index))
        )
    }

    private static func unpackRecordList(_ descriptor: NSAppleEventDescriptor) -> [NSAppleEventDescriptor] {
        if descriptor.descriptorType == typeAEList {
            let count = descriptor.numberOfItems
            guard count > 0 else { return [] }
            var items: [NSAppleEventDescriptor] = []
            items.reserveCapacity(count)
            for index in 1...count {
                if let item = descriptor.atIndex(index) {
                    items.append(item)
                }
            }
            return items
        }
        return [descriptor]
    }

    private func parseStringList(_ descriptor: NSAppleEventDescriptor) -> [String] {
        if descriptor.descriptorType == typeAEList {
            let count = descriptor.numberOfItems
            guard count > 0 else { return [] }
            var result: [String] = []
            result.reserveCapacity(count)
            for index in 1...count {
                if let value = Self.stringValue(of: descriptor.atIndex(index)), !value.isEmpty {
                    result.append(value)
                }
            }
            return result
        }
        if let value = Self.stringValue(of: descriptor), !value.isEmpty {
            return [value]
        }
        return []
    }

    private static func stringValue(of descriptor: NSAppleEventDescriptor?) -> String? {
        guard let descriptor else { return nil }
        if let string = descriptor.stringValue { return string }
        if descriptor.descriptorType == typeSInt64 || descriptor.descriptorType == typeSInt32 {
            return String(descriptor.int32Value)
        }
        return nil
    }

    /// Decodes a QuickDraw `Rect` (`qdrt`: 4x Int16 top, left, bottom, right) or 4-int list
    /// into `[left, top, right, bottom]` matching `HeliumWindowSelection`.
    private static func parseBounds(_ descriptor: NSAppleEventDescriptor?) -> [Int]? {
        guard let descriptor else { return nil }
        if descriptor.descriptorType == typeQDRectangle, descriptor.data.count == 8 {
            return descriptor.data.withUnsafeBytes { raw in
                let rect = raw.bindMemory(to: Int16.self)
                // QuickDraw Rect layout: top, left, bottom, right -> [left, top, right, bottom]
                return [Int(rect[1]), Int(rect[0]), Int(rect[3]), Int(rect[2])]
            }
        }
        if descriptor.descriptorType == typeAEList, descriptor.numberOfItems == 4 {
            return (1...4).map { Int(descriptor.atIndex($0)?.int32Value ?? 0) }
        }
        return nil
    }
}
