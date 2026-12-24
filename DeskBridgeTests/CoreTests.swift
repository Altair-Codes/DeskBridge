import XCTest
@testable import DeskBridgeCore

final class CoreTests: XCTestCase {
    func testMacPositionMappingsSwapAltAndWinOnBothSides() {
        XCTAssertEqual(KeyboardMode.windows.mappings, [KeyMapping(source: 0xe2, destination: 0xe3), KeyMapping(source: 0xe3, destination: 0xe2), KeyMapping(source: 0xe6, destination: 0xe7), KeyMapping(source: 0xe7, destination: 0xe6)])
        XCTAssertTrue(KeyboardMode.unchanged.mappings.isEmpty)
    }

    func testDeviceIdentityRequiresExternalAndCompleteIdentity() {
        let external = device(id: "1", builtIn: false)
        XCTAssertNotNil(external.matchingIdentity)
        XCTAssertNil(device(id: "2", builtIn: true).matchingIdentity)

        // macOS 26 / Intel USB 外接键盘可能不返回 Built-In 属性，需安全放行
        let usbNilBuiltIn = device(id: "3", builtIn: nil, transport: "USB")
        XCTAssertNotNil(usbNilBuiltIn.matchingIdentity)

        // 排除内置 Apple 键盘及非外部总线（SPI/未知）
        let appleInternalUSB = KeyboardDevice(id: "4", name: "Apple Internal Keyboard / Trackpad", vendorID: 0x05AC, productID: 0x027A, locationID: 123, transport: "USB", builtIn: nil)
        XCTAssertNil(appleInternalUSB.matchingIdentity)
        XCTAssertNil(device(id: "5", builtIn: nil, transport: "SPI").matchingIdentity)
        XCTAssertNil(device(id: "6", builtIn: nil, transport: "未知").matchingIdentity)

        XCTAssertTrue(external.matchingIdentity!.isUnique(in: [external]))
        XCTAssertFalse(external.matchingIdentity!.isUnique(in: [external, device(id: "2", builtIn: true)]))

        // 同物理设备多键盘接口（如 6KRO + NKRO）应通过 isCompatibleGroup，但与内置设备碰撞仍拦截
        let secondInterface = device(id: "7", builtIn: nil, transport: "USB")
        XCTAssertTrue(usbNilBuiltIn.matchingIdentity!.isCompatibleGroup(in: [usbNilBuiltIn, secondInterface]))
        XCTAssertFalse(usbNilBuiltIn.matchingIdentity!.isCompatibleGroup(in: [usbNilBuiltIn, device(id: "2", builtIn: true)]))
    }

    func testRestoreOnlyWhenOwnedValueStillPresent() {
        let original = [KeyMapping(source: 1, destination: 2)], applied = [KeyMapping(source: 1, destination: 3)]
        XCTAssertEqual(RestoreDecision.decide(current: applied, applied: applied, original: original), .restore)
        XCTAssertEqual(RestoreDecision.decide(current: original, applied: applied, original: original), .alreadyRestored)
        XCTAssertEqual(RestoreDecision.decide(current: [], applied: applied, original: original), .conflict)
    }

    func testConfigurationRoundTripAndFutureVersionRejection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(url: directory.appendingPathComponent("configuration.json"))
        var value = Configuration()
        value.preferredMode = .windows
        value.selectedDevice = DeviceIdentity(vendorID: 1, productID: 2, locationID: 3)
        value.themePreference = .classic
        value.displayPreferences["10-20-0"] = DisplayPreference(softwareBrightness: 0.8, colorTemperatureKelvin: 5000, gammaAdjust: 1.0, colorAdjustEnabled: true, hiDPIEnabled: true, preferredHiDPIWidth: 1920, preferredHiDPIHeight: 1080)
        value.mouseScroll = MouseScrollPreference(enabled: true, reverseVertical: true, reverseHorizontal: true, smoothScrolling: true, stepSize: 40, smoothDurationMs: 250, speedMultiplier: 1.5, shiftHorizontalScroll: true, excludedBundleIDs: ["com.apple.Terminal"])
        value.update = UpdatePreference(repository: "Altair-Codes/DeskBridge", autoCheckOnLaunch: false, skippedVersion: "v1.0.1")
        try store.save(value)
        XCTAssertEqual(try store.load(), value)
        try Data("{\"schemaVersion\":999}".utf8).write(to: store.url)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), "{\"schemaVersion\":999}")
    }

    private func device(id: String, builtIn: Bool?, transport: String = "USB") -> KeyboardDevice {
        KeyboardDevice(id: id, name: "Keyboard", vendorID: 1, productID: 2, locationID: 3, transport: transport, builtIn: builtIn)
    }
}

private final class TestBackend: DeviceMappingBackend {
    var mappings: [KeyMapping] = []
    var writes = 0
    func read(device: DeviceIdentity) throws -> [KeyMapping] { mappings }
    func write(device: DeviceIdentity, mappings: [KeyMapping]) throws { self.mappings = mappings; writes += 1 }
}

private final class TestJournal: MappingJournalStore {
    var value: MappingJournal?
    var failSave = false
    func load() throws -> MappingJournal? { value }
    func save(_ journal: MappingJournal) throws {
        if failSave { throw CocoaError(.fileWriteUnknown) }
        value = journal
    }
    func remove() throws { value = nil }
}

extension CoreTests {
    func testTransactionPreservesUnrelatedMappingsAndRestores() throws {
        let backend = TestBackend(), journal = TestJournal(), identity = DeviceIdentity(vendorID: 1, productID: 2, locationID: 3)
        let existing = KeyMapping(source: 4, destination: 5)
        backend.mappings = [existing]
        let transaction = MappingTransaction(backend: backend, journal: journal)
        try transaction.apply(device: identity, mappings: KeyboardMode.windows.mappings)
        XCTAssertEqual(backend.mappings.count, 5)
        XCTAssertNotNil(journal.value)
        try transaction.restore()
        XCTAssertEqual(backend.mappings, [existing])
        XCTAssertNil(journal.value)
    }

    func testTransactionRefusesConflictsAndDoesNotOverwriteExternalChange() throws {
        let backend = TestBackend(), journal = TestJournal(), identity = DeviceIdentity(vendorID: 1, productID: 2, locationID: 3)
        let transaction = MappingTransaction(backend: backend, journal: journal)
        backend.mappings = [KeyMapping(source: 0xe2, destination: 4)]
        XCTAssertThrowsError(try transaction.apply(device: identity, mappings: KeyboardMode.windows.mappings))
        XCTAssertEqual(backend.writes, 0)
        backend.mappings = []
        try transaction.apply(device: identity, mappings: KeyboardMode.windows.mappings)
        backend.mappings = [KeyMapping(source: 4, destination: 5)]
        XCTAssertThrowsError(try transaction.restore())
        XCTAssertEqual(backend.writes, 1)
        XCTAssertNotNil(journal.value)
    }

    func testTransactionNeverWritesWithoutDurableJournal() {
        let backend = TestBackend(), journal = TestJournal(), identity = DeviceIdentity(vendorID: 1, productID: 2, locationID: 3)
        journal.failSave = true
        XCTAssertThrowsError(try MappingTransaction(backend: backend, journal: journal).apply(device: identity, mappings: KeyboardMode.windows.mappings))
        XCTAssertEqual(backend.writes, 0)
    }

    func testJournalPersistsAcrossStoreInstances() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mapping-journal.json")
        let saved = MappingJournal(device: DeviceIdentity(vendorID: 1, productID: 2, locationID: 3), original: [], applied: KeyboardMode.windows.mappings)
        try FileMappingJournalStore(url: url).save(saved)
        let recovered = FileMappingJournalStore(url: url)
        XCTAssertEqual(try recovered.load(), saved)
        try recovered.remove()
        XCTAssertNil(try recovered.load())
    }
}

extension CoreTests {
    func testConfigurationV1AndV2MigrateToV3PreservingSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("configuration.json")

        let v1JSON = """
        {
          "schemaVersion": 1,
          "onboardingComplete": true,
          "preferredMode": "windows",
          "selectedDevice": { "vendorID": 100, "productID": 200, "locationID": 300 }
        }
        """
        try Data(v1JSON.utf8).write(to: url)
        let fromV1 = try ConfigurationStore(url: url).load()
        XCTAssertEqual(fromV1.schemaVersion, 3)
        XCTAssertTrue(fromV1.onboardingComplete)
        XCTAssertEqual(fromV1.preferredMode, .windows)
        XCTAssertEqual(fromV1.selectedDevice, DeviceIdentity(vendorID: 100, productID: 200, locationID: 300))
        XCTAssertFalse(fromV1.mouseScroll.enabled)
        XCTAssertEqual(fromV1.update.repository, "Altair-Codes/DeskBridge")

        let v2JSON = """
        {
          "schemaVersion": 2,
          "onboardingComplete": true,
          "preferredMode": "unchanged",
          "themePreference": "classic",
          "displayPreferences": {
            "1-2-0": { "colorAdjustEnabled": true, "colorTemperatureKelvin": 4800, "gammaAdjust": 1.0, "hiDPIEnabled": false, "softwareBrightness": 0.9 }
          }
        }
        """
        try Data(v2JSON.utf8).write(to: url)
        let fromV2 = try ConfigurationStore(url: url).load()
        XCTAssertEqual(fromV2.schemaVersion, 3)
        XCTAssertEqual(fromV2.themePreference, .classic)
        XCTAssertEqual(fromV2.displayPreferences["1-2-0"]?.colorTemperatureKelvin, 4800)
    }

    func testLegacyUpdateRepositoryNormalizesToDefault() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("configuration.json")

        let legacyRepoJSON = """
        {
          "schemaVersion": 3,
          "update": {
            "repository": "GarySongH/DeskBridge",
            "autoCheckOnLaunch": false,
            "skippedVersion": "v1.0.1"
          }
        }
        """
        try Data(legacyRepoJSON.utf8).write(to: url)
        let loaded = try ConfigurationStore(url: url).load()
        XCTAssertEqual(loaded.update.repository, "Altair-Codes/DeskBridge")
        XCTAssertFalse(loaded.update.autoCheckOnLaunch)
        XCTAssertEqual(loaded.update.skippedVersion, "v1.0.1")
    }

    func testAlreadyActiveUsableNativeHiDPIDoesNotNeedInjection() {
        let current = DisplayModeDescriptor(logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 100)
        let halfRes = DisplayModeDescriptor(logicalWidth: 1280, logicalHeight: 720, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 100)
        let eval = HiDPICalculator.evaluate(
            nativePixelWidth: 2560,
            nativePixelHeight: 1440,
            currentMode: current,
            availableModes: [
                current,
                DisplayModeDescriptor(logicalWidth: 2048, logicalHeight: 1152, pixelWidth: 4096, pixelHeight: 2304, refreshRate: 100),
                halfRes
            ],
            isBuiltIn: false
        )
        XCTAssertEqual(eval.status, .usableNativeActive)
        XCTAssertFalse(eval.needsOverrideInjection)
        // 必须隐藏过小的 1280×720 半倍档位，且置顶原分辨率 2560×1440
        XCTAssertEqual(eval.usableNativePresets.map(\.logicalWidth), [2560, 2048])
        XCTAssertTrue(eval.usableNativePresets.first?.isNativeResolutionMatch == true)
    }

    func test2KMonitorWithOnlyHalfRes1280x720RequiresOverrideInjection() {
        let current = DisplayModeDescriptor(logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 100)
        let halfRes = DisplayModeDescriptor(logicalWidth: 1280, logicalHeight: 720, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 100)
        let eval = HiDPICalculator.evaluate(
            nativePixelWidth: 2560,
            nativePixelHeight: 1440,
            currentMode: current,
            availableModes: [current, halfRes],
            isBuiltIn: false,
            customResolutions: [CustomLogicalResolution(width: 2304, height: 1296)]
        )
        XCTAssertEqual(eval.status, .needsOverrideInjection)
        XCTAssertTrue(eval.needsOverrideInjection)
        XCTAssertTrue(eval.usableNativePresets.isEmpty)
        XCTAssertFalse(eval.hasInPlaceHiDPIForCurrentResolution)
        XCTAssertFalse(eval.hasNativeResolutionHiDPIAvailable)
        XCTAssertEqual(eval.recommendedOverrideResolutions.first, CustomLogicalResolution(width: 2560, height: 1440))
        XCTAssertTrue(eval.recommendedOverrideResolutions.contains(CustomLogicalResolution(width: 2304, height: 1296)))
    }

    func testSkyLightHiddenNativeResolutionHiDPIIsDetectedAsInPlaceAvailable() {
        let currentLoDPI = DisplayModeDescriptor(logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 144)
        let skyLightHidden2x = DisplayModeDescriptor(logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 144)
        let eval = HiDPICalculator.evaluate(
            nativePixelWidth: 2560,
            nativePixelHeight: 1440,
            currentMode: currentLoDPI,
            availableModes: [currentLoDPI, skyLightHidden2x],
            isBuiltIn: false
        )
        XCTAssertEqual(eval.status, .usableNativeAvailable)
        XCTAssertTrue(eval.hasInPlaceHiDPIForCurrentResolution)
        XCTAssertTrue(eval.hasNativeResolutionHiDPIAvailable)
        let inPlace = eval.inPlacePreset(currentLogicalWidth: 2560, currentLogicalHeight: 1440, nativeWidth: 2560, nativeHeight: 1440)
        XCTAssertEqual(inPlace?.logicalWidth, 2560)
        XCTAssertEqual(inPlace?.logicalHeight, 1440)
        XCTAssertEqual(inPlace?.backingWidth, 5120)
        XCTAssertEqual(inPlace?.backingHeight, 2880)
    }

    func testNative4KMonitorRecognizes1080pHiDPIAsUsable() {
        let current = DisplayModeDescriptor(logicalWidth: 3840, logicalHeight: 2160, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60)
        let hidpi1080 = DisplayModeDescriptor(logicalWidth: 1920, logicalHeight: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60)
        let eval = HiDPICalculator.evaluate(
            nativePixelWidth: 3840,
            nativePixelHeight: 2160,
            currentMode: current,
            availableModes: [current, hidpi1080],
            isBuiltIn: false
        )
        XCTAssertEqual(eval.status, .usableNativeAvailable)
        XCTAssertFalse(eval.needsOverrideInjection)
        XCTAssertEqual(eval.usableNativePresets.first?.logicalWidth, 1920)
    }

    func testHiDPICalculatorClampsCustomAndUltrawideOverrideBounds() {
        let mSuperUW = DisplayModeDescriptor(logicalWidth: 5120, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 1440, refreshRate: 120)
        let eval = HiDPICalculator.evaluate(
            nativePixelWidth: 5120,
            nativePixelHeight: 1440,
            currentMode: mSuperUW,
            availableModes: [mSuperUW],
            isBuiltIn: false,
            customResolutions: [
                CustomLogicalResolution(width: 4000, height: 1440), // 2x 超出 7680 上限应被裁剪
                CustomLogicalResolution(width: 3440, height: 1440)
            ]
        )
        XCTAssertEqual(eval.status, .needsOverrideInjection)
        XCTAssertTrue(eval.recommendedOverrideResolutions.allSatisfy { $0.width * 2 <= 7680 && $0.height * 2 <= 4320 })
        XCTAssertFalse(eval.recommendedOverrideResolutions.contains(CustomLogicalResolution(width: 4000, height: 1440)))
        XCTAssertTrue(eval.recommendedOverrideResolutions.contains(CustomLogicalResolution(width: 3440, height: 1440)))
    }

    func testDisplayOverridePlistBuilderRoundTripAndPathFormat() throws {
        let path = DisplayOverridePath(vendorID: 0x1462, productID: 0x3fa5)
        XCTAssertEqual(path.vendorDirectoryName, "DisplayVendorID-1462")
        XCTAssertEqual(path.productFileName, "DisplayProductID-3fa5")
        XCTAssertEqual(path.fullPath, "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1462/DisplayProductID-3fa5")

        let resolutions = [
            CustomLogicalResolution(width: 2560, height: 1440),
            CustomLogicalResolution(width: 2048, height: 1152)
        ]
        let data = try DisplayOverridePlistBuilder.buildPlistData(
            vendorID: 0x1462,
            productID: 0x3fa5,
            productName: "MSI MP275Q",
            nativeWidth: 2560,
            nativeHeight: 1440,
            logicalResolutions: resolutions
        )

        let rawPlist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        XCTAssertNil(rawPlist[DisplayOverridePlistBuilder.legacyManagedKey])
        XCTAssertEqual(rawPlist["DisplayVendorID"] as? Int, 0x1462)
        XCTAssertEqual(rawPlist["DisplayProductID"] as? Int, 0x3fa5)

        let inspected = try XCTUnwrap(DisplayOverridePlistBuilder.inspectPlistData(data))
        XCTAssertTrue(inspected.hasValidBackingCompanions)
        XCTAssertFalse(inspected.hasLegacyCustomKey)
        XCTAssertTrue(inspected.isReadyAndValid)
        XCTAssertEqual(inspected.logicalResolutions, resolutions)

        // 旧版 v1.0.2 错误格式（缺少同尺寸 8 字节 [5120, 2880] 伴随条目且带有 DeskBridgeManaged 键）必须被识别为待升级
        var broken16 = Data()
        for word: UInt32 in [5120, 2880, 0x0000_0001, 0x0020_0000] {
            var be = word.bigEndian
            withUnsafeBytes(of: &be) { broken16.append(contentsOf: $0) }
        }
        var broken8WrongLogical = Data()
        for word: UInt32 in [2560, 1440] {
            var be = word.bigEndian
            withUnsafeBytes(of: &be) { broken8WrongLogical.append(contentsOf: $0) }
        }
        let brokenPlist: [String: Any] = [
            "DisplayVendorID": 0x1462,
            "DisplayProductID": 0x3fa5,
            "DeskBridgeManaged": true,
            "scale-resolutions": [broken16, broken8WrongLogical]
        ]
        let brokenData = try PropertyListSerialization.data(fromPropertyList: brokenPlist, format: .xml, options: 0)
        let brokenInspected = try XCTUnwrap(DisplayOverridePlistBuilder.inspectPlistData(brokenData))
        XCTAssertFalse(brokenInspected.hasValidBackingCompanions)
        XCTAssertTrue(brokenInspected.hasLegacyCustomKey)
        XCTAssertFalse(brokenInspected.isReadyAndValid)
    }

    func testColorTemperatureNeutralAndDirectionalGain() {
        let neutral = ColorTemperatureMath.rgbGain(forKelvin: 6500)
        XCTAssertEqual(neutral, RGBGain(red: 1.0, green: 1.0, blue: 1.0))

        let warm = ColorTemperatureMath.rgbGain(forKelvin: 3500)
        XCTAssertGreaterThan(warm.red, warm.blue)

        let cool = ColorTemperatureMath.rgbGain(forKelvin: 8500)
        XCTAssertGreaterThan(cool.blue, cool.red)
    }

    func testGammaLUTIdentityAndClamping() {
        let identity = ColorTemperatureMath.buildGammaLUT(entries: 256, brightness: 1.0, gamma: 1.0, kelvin: 6500)
        XCTAssertTrue(identity.isIdentity)
        XCTAssertEqual(identity.red.count, 256)

        let dimmed = ColorTemperatureMath.buildGammaLUT(entries: 256, brightness: 0.0, gamma: 2.5, kelvin: 3000)
        XCTAssertFalse(dimmed.isIdentity)
        XCTAssertTrue(dimmed.red.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
        XCTAssertGreaterThanOrEqual(Double(dimmed.red.last ?? 0), 0.14)
    }
}

// MARK: - 鼠标滚动引擎、热更新与高频压测
extension CoreTests {
    func testMouseScrollEngineRespectsTrackpadMouseInversionShiftAndExclusions() {
        let pref = MouseScrollPreference(
            enabled: true,
            reverseVertical: true,
            reverseHorizontal: false,
            smoothScrolling: false,
            speedMultiplier: 1.5,
            shiftHorizontalScroll: true,
            excludedBundleIDs: ["com.apple.Terminal"]
        )

        // 触控板连续手势必须原样放行
        let trackpad = MouseScrollInput(deltaY: -5, deltaX: 0, isContinuous: true, isShiftPressed: false, frontmostBundleID: "com.apple.Safari")
        XCTAssertEqual(MouseScrollEngine.decide(input: trackpad, preference: pref), .passthrough)

        // 外接鼠标垂直方向翻转
        let mouse = MouseScrollInput(deltaY: 2, deltaX: 0, isContinuous: false, isShiftPressed: false, frontmostBundleID: "com.apple.Safari")
        XCTAssertEqual(MouseScrollEngine.decide(input: mouse, preference: pref), .direct(deltaX: 0, deltaY: -3))

        // 按住 Shift 垂直滚轮转为水平滚动
        let shiftMouse = MouseScrollInput(deltaY: 2, deltaX: 0, isContinuous: false, isShiftPressed: true, frontmostBundleID: "com.apple.Safari")
        XCTAssertEqual(MouseScrollEngine.decide(input: shiftMouse, preference: pref), .direct(deltaX: -3, deltaY: 0))

        // 例外应用（不区分大小写）原样放行
        let excluded = MouseScrollInput(deltaY: 2, deltaX: 0, isContinuous: false, isShiftPressed: false, frontmostBundleID: "com.apple.terminal")
        XCTAssertEqual(MouseScrollEngine.decide(input: excluded, preference: pref), .passthrough)
    }

    func testSmoothScrollStateAccumulatesCancelsOppositeAndConverges() {
        var state = SmoothScrollState()
        state.addImpulse(dx: 0, dy: 40)
        state.addImpulse(dx: 0, dy: 40)
        XCTAssertEqual(state.remainingY, 80)

        // 反向滚动时立刻清零旧动量
        state.addImpulse(dx: 0, dy: -20)
        XCTAssertEqual(state.remainingY, -20)

        var total = 0.0
        var finished = false
        for _ in 0..<200 {
            let step = state.step(dt: 0.008, durationMs: 220)
            total += step.dy
            if step.isFinished {
                finished = true
                break
            }
        }
        XCTAssertTrue(finished)
        XCTAssertTrue(state.isIdle)
        XCTAssertEqual(total, -20, accuracy: 0.001)
    }

    func testSemanticVersionAndReleaseAssetEvaluation() {
        XCTAssertLessThan(SemanticVersion(parsing: "v1.0.0")!, SemanticVersion(parsing: "1.0.1")!)
        XCTAssertLessThan(SemanticVersion(parsing: "1.2.0-beta.1")!, SemanticVersion(parsing: "1.2.0")!)

        let payload = GitHubReleasePayload(
            tagName: "v1.1.0",
            name: "DeskBridge v1.1.0",
            body: "Add smooth mouse scroll",
            htmlURL: URL(string: "https://github.com/Altair-Codes/DeskBridge/releases/tag/v1.1.0")!,
            publishedAt: "2026-11-30T10:00:00Z",
            draft: false,
            prerelease: false,
            assets: [
                GitHubReleaseAsset(name: "source-extra.zip", browserDownloadURL: URL(string: "https://example.com/extra.zip")!, size: 100),
                GitHubReleaseAsset(name: "DeskBridge-v1.1.0.zip", browserDownloadURL: URL(string: "https://example.com/DeskBridge-v1.1.0.zip")!, size: 2048),
                GitHubReleaseAsset(name: "DeskBridge-v1.1.0.zip.sha256", browserDownloadURL: URL(string: "https://example.com/DeskBridge-v1.1.0.zip.sha256")!, size: 90)
            ]
        )

        let result = AppUpdateCore.evaluate(currentVersionString: "1.0.0", release: payload)
        guard case .updateAvailable(let info) = result else {
            return XCTFail("Expected updateAvailable")
        }
        XCTAssertEqual(info.zipAsset.name, "DeskBridge-v1.1.0.zip")
        XCTAssertEqual(info.sha256Asset?.name, "DeskBridge-v1.1.0.zip.sha256")
        XCTAssertEqual(
            AppUpdateCore.parseSHA256Checksum(from: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  DeskBridge-v1.1.0.zip\n"),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
    }

    // MARK: - 高频压力测试

    func testStressMouseScroll50kEventsAndSmoothConvergence() {
        let pref = MouseScrollPreference(
            enabled: true,
            reverseVertical: true,
            reverseHorizontal: true,
            smoothScrolling: true,
            stepSize: 48,
            smoothDurationMs: 240,
            speedMultiplier: 2.0,
            shiftHorizontalScroll: true,
            excludedBundleIDs: ["com.apple.Terminal"]
        )
        var smooth = SmoothScrollState()
        let start = CFAbsoluteTimeGetCurrent()

        for i in 0..<50_000 {
            let isTrackpad = (i % 7 == 0)
            let isExcluded = (i % 13 == 0)
            let isOpposite = (i % 19 == 0)
            let input = MouseScrollInput(
                deltaY: isOpposite ? -3.0 : 2.0,
                deltaX: (i % 11 == 0) ? 1.0 : 0.0,
                isContinuous: isTrackpad,
                isShiftPressed: (i % 5 == 0),
                frontmostBundleID: isExcluded ? "com.apple.Terminal" : "com.apple.Safari"
            )
            if case .smoothImpulse(let dx, let dy) = MouseScrollEngine.decide(input: input, preference: pref) {
                smooth.addImpulse(dx: dx, dy: dy)
                let step = smooth.step(dt: 0.008, durationMs: pref.smoothDurationMs)
                XCTAssertTrue(step.dx.isFinite && step.dy.isFinite)
                XCTAssertLessThanOrEqual(abs(smooth.remainingX), 1800.0)
                XCTAssertLessThanOrEqual(abs(smooth.remainingY), 1800.0)
            }
        }

        // 收敛阶段必须干净归零
        var settled = false
        for _ in 0..<300 {
            let step = smooth.step(dt: 0.008, durationMs: pref.smoothDurationMs)
            XCTAssertTrue(step.dx.isFinite && step.dy.isFinite)
            if step.isFinished {
                settled = true
                break
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertTrue(settled)
        XCTAssertTrue(smooth.isIdle)
        XCTAssertLessThan(elapsed, 0.5)
    }

    func testStressHiDPIAndColorLUTBatchGeneration() {
        let start = CFAbsoluteTimeGetCurrent()
        let resolutions = [(1920, 1080), (2560, 1440), (3440, 1440), (5120, 1440), (3840, 2160)]
        for i in 0..<1_000 {
            let res = resolutions[i % resolutions.count]
            let mode = DisplayModeDescriptor(logicalWidth: res.0, logicalHeight: res.1, pixelWidth: res.0, pixelHeight: res.1, refreshRate: 120)
            let eval = HiDPICalculator.evaluate(nativePixelWidth: res.0, nativePixelHeight: res.1, currentMode: mode, availableModes: [mode], isBuiltIn: false)
            XCTAssertTrue(eval.recommendedOverrideResolutions.allSatisfy { $0.width * 2 <= 7680 && $0.height * 2 <= 4320 })

            let kelvin = 2700.0 + Double((i * 73) % 6300)
            let lut = ColorTemperatureMath.buildGammaLUT(entries: 256, brightness: 0.5, gamma: 1.15, kelvin: kelvin)
            XCTAssertEqual(lut.red.count, 256)
            XCTAssertTrue(lut.red.allSatisfy { $0 >= 0 && $0 <= 1 })
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 0.5)
    }

    func testStressMouseScroll100kMixedTrackpadAndMouseZeroLeak() {
        let pref = MouseScrollPreference(
            enabled: true,
            reverseVertical: true,
            reverseHorizontal: true,
            smoothScrolling: true,
            stepSize: 48,
            smoothDurationMs: 240,
            speedMultiplier: 1.8,
            shiftHorizontalScroll: true,
            excludedBundleIDs: ["com.apple.Terminal", "com.microsoft.VSCode"]
        )
        var smooth = SmoothScrollState()
        let start = CFAbsoluteTimeGetCurrent()
        var passthroughCount = 0
        var smoothImpulseCount = 0

        for i in 0..<100_000 {
            let isTrackpad = (i % 2 == 0)
            let isExcluded = (i % 17 == 0)
            let isOpposite = (i % 23 == 0)
            let input = MouseScrollInput(
                deltaY: isOpposite ? -2.0 : 3.0,
                deltaX: (i % 13 == 0) ? 1.0 : 0.0,
                isContinuous: isTrackpad,
                isShiftPressed: (i % 9 == 0),
                frontmostBundleID: isExcluded ? "com.microsoft.vscode" : "com.apple.Safari"
            )
            switch MouseScrollEngine.decide(input: input, preference: pref) {
            case .passthrough:
                passthroughCount += 1
            case .direct:
                XCTFail("Expected smoothImpulse when smoothScrolling is true")
            case .smoothImpulse(let dx, let dy):
                smoothImpulseCount += 1
                smooth.addImpulse(dx: dx, dy: dy)
                let step = smooth.step(dt: 0.012, durationMs: pref.smoothDurationMs)
                XCTAssertTrue(step.dx.isFinite && step.dy.isFinite)
                XCTAssertLessThanOrEqual(abs(smooth.remainingX), 1800.0)
                XCTAssertLessThanOrEqual(abs(smooth.remainingY), 1800.0)
            }
        }

        var settled = false
        for _ in 0..<300 {
            let step = smooth.step(dt: 0.012, durationMs: pref.smoothDurationMs)
            XCTAssertTrue(step.dx.isFinite && step.dy.isFinite)
            if step.isFinished {
                settled = true
                break
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertGreaterThan(passthroughCount, 50_000)
        XCTAssertGreaterThan(smoothImpulseCount, 40_000)
        XCTAssertTrue(settled)
        XCTAssertTrue(smooth.isIdle)
        XCTAssertLessThan(elapsed, 0.5)
    }

    func testStressRapidSliderGammaLUT10kUpdates() {
        var buildElapsed: CFAbsoluteTime = 0
        for i in 0..<10_000 {
            let brightness = 0.25 + Double(i % 76) * 0.01
            let gamma = 0.70 + Double(i % 36) * 0.02
            let kelvin = 2700.0 + Double((i * 50) % 6300)
            let t0 = CFAbsoluteTimeGetCurrent()
            let lut = ColorTemperatureMath.buildGammaLUT(
                entries: 256,
                brightness: brightness,
                gamma: gamma,
                kelvin: kelvin
            )
            buildElapsed += CFAbsoluteTimeGetCurrent() - t0
            XCTAssertEqual(lut.red.count, 256)
            XCTAssertEqual(lut.green.count, 256)
            XCTAssertEqual(lut.blue.count, 256)
            XCTAssertTrue(lut.red.allSatisfy { $0.isFinite && $0 >= 0.0 && $0 <= 1.0 })
            XCTAssertTrue(lut.green.allSatisfy { $0.isFinite && $0 >= 0.0 && $0 <= 1.0 })
            XCTAssertTrue(lut.blue.allSatisfy { $0.isFinite && $0 >= 0.0 && $0 <= 1.0 })
        }
        XCTAssertLessThan(buildElapsed, 0.5)
    }

    func testStressOverridePlistBuildAndInspect2kIterations() throws {
        let resolutions = [
            CustomLogicalResolution(width: 2560, height: 1440),
            CustomLogicalResolution(width: 2048, height: 1152),
            CustomLogicalResolution(width: 1920, height: 1080)
        ]
        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<2_000 {
            let data = try DisplayOverridePlistBuilder.buildPlistData(
                vendorID: 0x1462,
                productID: 0x3fa5 + UInt32(i % 5),
                productName: "MSI MP275Q",
                nativeWidth: 2560,
                nativeHeight: 1440,
                logicalResolutions: resolutions
            )
            let inspected = DisplayOverridePlistBuilder.inspectPlistData(data)
            XCTAssertEqual(inspected?.isReadyAndValid, true)
            XCTAssertEqual(inspected?.logicalResolutions, resolutions)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 0.8)
    }

    func testStressSemanticVersionAndReleaseMatching() {
        let start = CFAbsoluteTimeGetCurrent()
        let payload = GitHubReleasePayload(
            tagName: "v2.4.1",
            name: "v2.4.1",
            body: "Release",
            htmlURL: URL(string: "https://github.com/Altair-Codes/DeskBridge/releases/tag/v2.4.1")!,
            publishedAt: nil,
            draft: false,
            prerelease: false,
            assets: [
                GitHubReleaseAsset(name: "DeskBridge-v2.4.1.zip", browserDownloadURL: URL(string: "https://example.com/app.zip")!, size: 123)
            ]
        )
        for i in 0..<5_000 {
            let ver = "1.\(i % 10).\(i % 20)"
            let res = AppUpdateCore.evaluate(currentVersionString: ver, release: payload)
            if case .updateAvailable(let info) = res {
                XCTAssertEqual(info.version, SemanticVersion(major: 2, minor: 4, patch: 1))
            } else {
                XCTFail("Expected updateAvailable for \(ver)")
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 0.5)
    }

    func testDisplayRoleClassifierAndLocalizedNames() {
        // 单屏场景始终为主屏
        XCTAssertEqual(DisplayRoleClassifier.classify(isMain: true, isPhysicallyMirrored: false, totalPhysicalDisplayCount: 1), .main)
        XCTAssertEqual(DisplayRoleClassifier.classify(isMain: false, isPhysicallyMirrored: true, totalPhysicalDisplayCount: 1), .main)

        // 双屏：外接为主屏 + 内屏为扩展屏
        let externalMain = DisplayRoleClassifier.classify(isMain: true, isPhysicallyMirrored: false, totalPhysicalDisplayCount: 2)
        let builtInExtended = DisplayRoleClassifier.classify(isMain: false, isPhysicallyMirrored: false, totalPhysicalDisplayCount: 2)
        XCTAssertEqual(externalMain, .main)
        XCTAssertEqual(builtInExtended, .extended)
        XCTAssertEqual(DisplayRoleClassifier.badgeTitle(isBuiltIn: false, role: externalMain), "外接 · 主屏")
        XCTAssertEqual(DisplayRoleClassifier.badgeTitle(isBuiltIn: true, role: builtInExtended), "内屏 · 扩展屏")

        // 双屏：内屏为主屏 + 外接为扩展屏
        let builtInMain = DisplayRoleClassifier.classify(isMain: true, isPhysicallyMirrored: false, totalPhysicalDisplayCount: 2)
        let externalExtended = DisplayRoleClassifier.classify(isMain: false, isPhysicallyMirrored: false, totalPhysicalDisplayCount: 2)
        XCTAssertEqual(DisplayRoleClassifier.badgeTitle(isBuiltIn: true, role: builtInMain), "内屏 · 主屏")
        XCTAssertEqual(DisplayRoleClassifier.badgeTitle(isBuiltIn: false, role: externalExtended), "外接 · 扩展屏")

        // 物理镜像屏
        let mirrored = DisplayRoleClassifier.classify(isMain: false, isPhysicallyMirrored: true, totalPhysicalDisplayCount: 2)
        XCTAssertEqual(mirrored, .mirrored)
        XCTAssertEqual(DisplayRoleClassifier.badgeTitle(isBuiltIn: false, role: mirrored), "外接 · 镜像屏")

        // 名称本地化
        XCTAssertEqual(DisplayRoleClassifier.localizedDisplayName(rawName: "Built-in Retina Display", isBuiltIn: true, displayID: 1), "内建视网膜显示屏")
        XCTAssertEqual(DisplayRoleClassifier.localizedDisplayName(rawName: "Color LCD", isBuiltIn: true, displayID: 1), "内建显示屏")
        XCTAssertEqual(DisplayRoleClassifier.localizedDisplayName(rawName: nil, isBuiltIn: true, displayID: 1), "内建显示屏")
        XCTAssertEqual(DisplayRoleClassifier.localizedDisplayName(rawName: "Redmi 27 NU", isBuiltIn: false, displayID: 3), "Redmi 27 NU")
        XCTAssertEqual(DisplayRoleClassifier.localizedDisplayName(rawName: " ", isBuiltIn: false, displayID: 9), "外接显示器 #9")
    }

    func testFallbackWebReleaseTagParsingAndPayloadEvaluation() {
        let releaseURL = URL(string: "https://github.com/Altair-Codes/DeskBridge/releases/tag/v1.0.2")!
        XCTAssertEqual(AppUpdateCore.parseTagName(fromReleaseURL: releaseURL), "v1.0.2")
        XCTAssertNil(AppUpdateCore.parseTagName(fromReleaseURL: URL(string: "https://github.com/Altair-Codes/DeskBridge/releases/latest")!))

        let payload = AppUpdateCore.makeFallbackPayload(owner: "Altair-Codes", repo: "DeskBridge", tagName: "v1.0.2", zipSize: 3_304_835)
        XCTAssertNotNil(payload)

        if let payload,
           case .updateAvailable(let info) = AppUpdateCore.evaluate(currentVersionString: "1.0.1", release: payload) {
            XCTAssertEqual(info.tagName, "v1.0.2")
            XCTAssertEqual(info.zipAsset.name, "DeskBridge-v1.0.2.zip")
            XCTAssertEqual(info.zipAsset.browserDownloadURL.absoluteString, "https://github.com/Altair-Codes/DeskBridge/releases/download/v1.0.2/DeskBridge-v1.0.2.zip")
            XCTAssertEqual(info.sha256Asset?.name, "DeskBridge-v1.0.2.zip.sha256")
        } else {
            XCTFail("Expected fallback payload to evaluate as updateAvailable")
        }
    }

    func testLegacyWinlayV2ConfigurationMigratesCleanlyWithoutError() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("configuration.json")

        let winlayJSON = """
        {
          "enabledDevices": [
            { "locationID": 340787200, "productID": 725, "vendorID": 5426 }
          ],
          "mouseScroll": {
            "applications": [
              { "bundleID": "com.apple.Terminal", "enabled": false },
              { "bundleID": "com.apple.Safari", "enabled": true }
            ],
            "enabled": false,
            "global": {
              "duration": 0.09,
              "reverseHorizontal": false,
              "reverseVertical": true,
              "smoothHorizontal": false,
              "smoothVertical": true,
              "speed": 3.5
            }
          },
          "onboardingComplete": true,
          "preferredMode": "unchanged",
          "profiles": [],
          "schemaVersion": 2,
          "selectedDevice": { "locationID": 340787200, "productID": 725, "vendorID": 5426 },
          "showDockIcon": false,
          "showMenuBarIcon": false
        }
        """
        try Data(winlayJSON.utf8).write(to: url)

        let store = ConfigurationStore(url: url)
        let migrated = try store.load()
        XCTAssertEqual(migrated.schemaVersion, 3)
        XCTAssertTrue(migrated.onboardingComplete)
        XCTAssertEqual(migrated.selectedDevice, DeviceIdentity(vendorID: 5426, productID: 725, locationID: 340787200))
        XCTAssertFalse(migrated.mouseScroll.enabled)
        XCTAssertTrue(migrated.mouseScroll.reverseVertical)
        XCTAssertFalse(migrated.mouseScroll.reverseHorizontal)
        XCTAssertTrue(migrated.mouseScroll.smoothScrolling)
        XCTAssertEqual(migrated.mouseScroll.smoothDurationMs, 100.0)
        XCTAssertEqual(migrated.mouseScroll.speedMultiplier, 3.0)
        XCTAssertEqual(migrated.mouseScroll.excludedBundleIDs, ["com.apple.Terminal"])

        try store.save(migrated)
        XCTAssertEqual(try store.load(), migrated)
    }

    func testEDIDParserExtractsPreferredNativePixels() {
        func makeEDID(width: Int, height: Int) -> Data {
            var bytes = [UInt8](repeating: 0, count: 128)
            let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
            bytes.replaceSubrange(0..<8, with: header)
            // Pixel clock non-zero at 54..55
            bytes[54] = 0x4D
            bytes[55] = 0xD0
            bytes[56] = UInt8(width & 0xFF)
            bytes[58] = UInt8(((width >> 8) & 0x0F) << 4)
            bytes[59] = UInt8(height & 0xFF)
            bytes[61] = UInt8(((height >> 8) & 0x0F) << 4)
            return Data(bytes)
        }

        let edid4K = makeEDID(width: 3840, height: 2160)
        let parsed4K = EDIDParser.preferredNativePixels(from: edid4K)
        XCTAssertEqual(parsed4K?.width, 3840)
        XCTAssertEqual(parsed4K?.height, 2160)

        let edid2K = makeEDID(width: 2560, height: 1440)
        let parsed2K = EDIDParser.preferredNativePixels(from: edid2K)
        XCTAssertEqual(parsed2K?.width, 2560)
        XCTAssertEqual(parsed2K?.height, 1440)

        XCTAssertNil(EDIDParser.preferredNativePixels(from: Data([0x00, 0xFF, 0xFF])))
        var badHeader = edid4K
        badHeader[0] = 0x01
        XCTAssertNil(EDIDParser.preferredNativePixels(from: badHeader))
    }

    func testCombinedBrightnessMathDecomposeCombineAndLegacyPreferenceDefault() throws {
        // 0% -> 硬件 0, 软件 0.18
        let zero = CombinedBrightnessMath.decompose(0.0)
        XCTAssertEqual(zero.hardwareRatio, 0.0, accuracy: 0.0001)
        XCTAssertEqual(zero.softwareBrightness, CombinedBrightnessMath.minSoftwareBrightness, accuracy: 0.0001)

        // 分界点 20% -> 硬件 0, 软件 1.0
        let split = CombinedBrightnessMath.decompose(CombinedBrightnessMath.softwareCutoff)
        XCTAssertEqual(split.hardwareRatio, 0.0, accuracy: 0.0001)
        XCTAssertEqual(split.softwareBrightness, 1.0, accuracy: 0.0001)

        // 100% -> 硬件 1.0, 软件 1.0
        let full = CombinedBrightnessMath.decompose(1.0)
        XCTAssertEqual(full.hardwareRatio, 1.0, accuracy: 0.0001)
        XCTAssertEqual(full.softwareBrightness, 1.0, accuracy: 0.0001)

        // 全程可逆往返 + 单调递增
        var prevHW = -1.0
        var prevSW = -1.0
        for step in 0...100 {
            let v = Double(step) / 100.0
            let dec = CombinedBrightnessMath.decompose(v)
            XCTAssertGreaterThanOrEqual(dec.hardwareRatio, prevHW - 1e-9)
            XCTAssertGreaterThanOrEqual(dec.softwareBrightness, prevSW - 1e-9)
            prevHW = dec.hardwareRatio
            prevSW = dec.softwareBrightness
            let roundTrip = CombinedBrightnessMath.combine(hardwareRatio: dec.hardwareRatio, softwareBrightness: dec.softwareBrightness)
            XCTAssertEqual(roundTrip, v, accuracy: 0.0005)
        }

        // 缺少 combinedBrightnessEnabled 字段的旧 DisplayPreference 默认开启组合亮度
        let legacyPrefData = Data("{\"softwareBrightness\":0.9}".utf8)
        let decodedPref = try JSONDecoder().decode(DisplayPreference.self, from: legacyPrefData)
        XCTAssertTrue(decodedPref.combinedBrightnessEnabled)
        XCTAssertEqual(decodedPref.softwareBrightness, 0.9, accuracy: 0.0001)
    }
}

// MARK: - 自定义单键映射与组合快捷键映射
extension CoreTests {
    func testSingleKeyMappingResolutionConflictsAndAppliedDiff() {
        // 默认 Mac 布局与 KeyboardMode.windows.mappings 一致
        guard case .valid(let defaultMappings) = SingleKeyMappingEngine.resolve(rules: SingleKeyRule.defaultMacLayout) else {
            return XCTFail("Expected defaultMacLayout to resolve validly")
        }
        let expectedWindows = KeyboardMode.windows.mappings.sorted { $0.source < $1.source }
        XCTAssertEqual(defaultMappings, expectedWindows)
        XCTAssertTrue(SingleKeyMappingEngine.isMatchingApplied(rules: SingleKeyRule.defaultMacLayout, applied: expectedWindows))

        // 禁用跳过 + 自定义 CapsLock -> Esc 生效 + 差异检测
        var edited = SingleKeyRule.defaultMacLayout
        edited.append(SingleKeyRule(sourceUsage: 0x39, destinationUsage: 0x29, enabled: true))
        edited.append(SingleKeyRule(sourceUsage: 0x65, destinationUsage: 0xE7, enabled: false))
        guard case .valid(let customMappings) = SingleKeyMappingEngine.resolve(rules: edited) else {
            return XCTFail("Expected custom single-key rules to resolve")
        }
        XCTAssertEqual(customMappings.count, 5)
        XCTAssertFalse(SingleKeyMappingEngine.isMatchingApplied(rules: edited, applied: expectedWindows))
        XCTAssertTrue(SingleKeyMappingEngine.isMatchingApplied(rules: edited, applied: customMappings))

        // 重复源冲突与自映射拦截
        let dupRules = [
            SingleKeyRule(sourceUsage: 0x39, destinationUsage: 0x29, enabled: true),
            SingleKeyRule(sourceUsage: 0x39, destinationUsage: 0xE0, enabled: true)
        ]
        XCTAssertEqual(SingleKeyMappingEngine.resolve(rules: dupRules), .duplicateSource(0x39))

        let selfRules = [SingleKeyRule(sourceUsage: 0x39, destinationUsage: 0x39, enabled: true)]
        XCTAssertEqual(SingleKeyMappingEngine.resolve(rules: selfRules), .selfMapping(0x39))
        XCTAssertEqual(SingleKeyMappingEngine.resolve(rules: []), .empty)

        // 预设合并去重
        let mergeOutcome = SingleKeyMappingEngine.mergePreset(
            SingleKeyPreset.swapCapsAndLeftControl.rules,
            into: [SingleKeyRule(sourceUsage: 0x39, destinationUsage: 0x29)]
        )
        XCTAssertEqual(mergeOutcome.addedCount, 1)
        XCTAssertEqual(mergeOutcome.skippedCount, 1)
        XCTAssertEqual(mergeOutcome.merged.count, 2)
    }

    func testShortcutMappingEngineMatchingScopeExclusionsAndKeyUpPairing() {
        let ctrlC = KeyCombo(keyCode: 0x08, modifiers: .control)
        let cmdC = KeyCombo(keyCode: 0x08, modifiers: .command)
        let home = KeyCombo(keyCode: 0x73)
        let cmdLeft = KeyCombo(keyCode: 0x7B, modifiers: .command)
        let optH = KeyCombo(keyCode: 0x04, modifiers: .option)
        let leftArrow = KeyCombo(keyCode: 0x7B)

        let rules = [
            ShortcutRule(name: "复制", source: ctrlC, destination: cmdC),
            ShortcutRule(name: "行首", source: home, destination: cmdLeft),
            ShortcutRule(name: "Vim 左", source: optH, destination: leftArrow)
        ]
        var pref = ShortcutMappingPreference(
            enabled: false,
            scope: .onlyWhenExternalKeyboardConnected,
            rules: rules,
            excludedBundleIDs: ["com.apple.Terminal"]
        )

        // 总开关关闭时不应启动 Tap
        XCTAssertFalse(ShortcutMappingEngine.shouldRunTap(preference: pref, isExternalKeyboardOnline: true))

        // 仅外接键盘在线时：离线不启动、在线启动
        pref.enabled = true
        XCTAssertFalse(ShortcutMappingEngine.shouldRunTap(preference: pref, isExternalKeyboardOnline: false))
        XCTAssertTrue(ShortcutMappingEngine.shouldRunTap(preference: pref, isExternalKeyboardOnline: true))

        // 全局模式即使无外接键盘也启动
        pref.scope = .always
        XCTAssertTrue(ShortcutMappingEngine.shouldRunTap(preference: pref, isExternalKeyboardOnline: false))

        var state = ShortcutRemapState()

        // 精确修饰键匹配：⌃⇧C 不匹配 ⌃C
        let ctrlShiftC = ShortcutKeyInput(keyCode: 0x08, modifiers: [.control, .shift], isKeyDown: true, frontmostBundleID: "com.apple.Safari")
        XCTAssertEqual(state.process(input: ctrlShiftC, preference: pref, isExternalKeyboardOnline: true, isRecordingSuspended: false), .passthrough)

        // 录制暂停与例外应用（大小写无关）均放行
        let ctrlCDown = ShortcutKeyInput(keyCode: 0x08, modifiers: .control, isKeyDown: true, frontmostBundleID: "com.apple.Safari")
        XCTAssertEqual(state.process(input: ctrlCDown, preference: pref, isExternalKeyboardOnline: true, isRecordingSuspended: true), .passthrough)
        let terminalDown = ShortcutKeyInput(keyCode: 0x08, modifiers: .control, isKeyDown: true, frontmostBundleID: "com.apple.terminal")
        XCTAssertEqual(state.process(input: terminalDown, preference: pref, isExternalKeyboardOnline: true, isRecordingSuspended: false), .passthrough)

        // Home -> ⌘← 与 ⌥H -> ← 命中，且修饰键先松开后的 keyUp 仍配对释放，绝不卡键
        let homeDown = ShortcutKeyInput(keyCode: 0x73, modifiers: [], isKeyDown: true, frontmostBundleID: "com.apple.Safari")
        XCTAssertEqual(state.process(input: homeDown, preference: pref, isExternalKeyboardOnline: true, isRecordingSuspended: false), .remap(destination: cmdLeft))

        let optHDown = ShortcutKeyInput(keyCode: 0x04, modifiers: .option, isKeyDown: true, frontmostBundleID: "com.apple.Safari")
        XCTAssertEqual(state.process(input: optHDown, preference: pref, isExternalKeyboardOnline: true, isRecordingSuspended: false), .remap(destination: leftArrow))
        XCTAssertEqual(state.activeRemapCount, 2)

        // 用户先松开 Option 键，再松开 H 键（此时 modifiers 为空），仍必须返回 .remap(leftArrow)
        let hUpWithoutOpt = ShortcutKeyInput(keyCode: 0x04, modifiers: [], isKeyDown: false, frontmostBundleID: "com.apple.Terminal")
        XCTAssertEqual(state.process(input: hUpWithoutOpt, preference: pref, isExternalKeyboardOnline: false, isRecordingSuspended: false), .remap(destination: leftArrow))
        let homeUp = ShortcutKeyInput(keyCode: 0x73, modifiers: [], isKeyDown: false, frontmostBundleID: "com.apple.Safari")
        XCTAssertEqual(state.process(input: homeUp, preference: pref, isExternalKeyboardOnline: true, isRecordingSuspended: false), .remap(destination: cmdLeft))
        XCTAssertEqual(state.activeRemapCount, 0)

        // 候选规则校验：拦截裸字母、自映射、重复源
        XCTAssertNotNil(ShortcutMappingEngine.validateCandidate(source: KeyCombo(keyCode: 0x08), destination: cmdC, existingRules: rules))
        XCTAssertNotNil(ShortcutMappingEngine.validateCandidate(source: cmdC, destination: cmdC, existingRules: rules))
        XCTAssertNotNil(ShortcutMappingEngine.validateCandidate(source: ctrlC, destination: KeyCombo(keyCode: 0x09, modifiers: .command), existingRules: rules))
        XCTAssertNil(ShortcutMappingEngine.validateCandidate(source: KeyCombo(keyCode: 0x09, modifiers: .control), destination: KeyCombo(keyCode: 0x09, modifiers: .command), existingRules: rules))

        // 预设包合并去重
        let presetOutcome = ShortcutMappingEngine.mergePresets(ShortcutPresetPack.windowsEditing.rules, into: rules)
        XCTAssertEqual(presetOutcome.addedCount, 9) // 10 条中 ⌃C 已存在
        XCTAssertEqual(presetOutcome.skippedCount, 1)
    }

    func testConfigurationPersistsKeyboardCustomizationsAndMigratesLegacyWithoutFields() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("configuration.json")

        var config = Configuration()
        config.singleKeyMappings = [SingleKeyRule(sourceUsage: 0x39, destinationUsage: 0x29, enabled: true)]
        config.shortcutMapping = ShortcutMappingPreference(
            enabled: true,
            scope: .onlyWhenExternalKeyboardConnected,
            rules: ShortcutPresetPack.vimArrows.rules,
            excludedBundleIDs: ["com.apple.Terminal"]
        )
        let store = ConfigurationStore(url: url)
        try store.save(config)
        XCTAssertEqual(try store.load(), config)

        // 旧版配置缺少 singleKeyMappings 与 shortcutMapping 字段时应安全回退默认值
        let legacyV3JSON = """
        {
          "schemaVersion": 3,
          "onboardingComplete": true,
          "preferredMode": "windows"
        }
        """
        try Data(legacyV3JSON.utf8).write(to: url)
        let migrated = try store.load()
        XCTAssertEqual(migrated.schemaVersion, 3)
        XCTAssertEqual(migrated.singleKeyMappings, SingleKeyRule.defaultMacLayout)
        XCTAssertFalse(migrated.shortcutMapping.enabled)
        XCTAssertTrue(migrated.shortcutMapping.rules.isEmpty)
    }

    func testStressShortcutRemapState50kEventsZeroLeak() {
        let pref = ShortcutMappingPreference(
            enabled: true,
            scope: .always,
            rules: ShortcutPresetPack.windowsEditing.rules + ShortcutPresetPack.windowsNavigation.rules,
            excludedBundleIDs: ["com.apple.Terminal"]
        )
        var state = ShortcutRemapState()
        let start = CFAbsoluteTimeGetCurrent()
        var remappedCount = 0

        for i in 0..<25_000 {
            let keyCode: UInt16 = (i % 2 == 0) ? 0x08 : 0x73
            let mods: ShortcutModifier = (i % 2 == 0) ? .control : []
            let bundle = (i % 13 == 0) ? "com.apple.Terminal" : "com.apple.Safari"

            let down = ShortcutKeyInput(keyCode: keyCode, modifiers: mods, isKeyDown: true, frontmostBundleID: bundle)
            if case .remap = state.process(input: down, preference: pref, isExternalKeyboardOnline: true, isRecordingSuspended: false) {
                remappedCount += 1
            }

            let up = ShortcutKeyInput(keyCode: keyCode, modifiers: [], isKeyDown: false, frontmostBundleID: bundle)
            _ = state.process(input: up, preference: pref, isExternalKeyboardOnline: true, isRecordingSuspended: false)
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertGreaterThan(remappedCount, 20_000)
        XCTAssertEqual(state.activeRemapCount, 0)
        XCTAssertLessThan(elapsed, 0.5)
    }

    func testTransactionReconcileCoversFreshAlreadyAppliedResetAndRuleUpdate() throws {
        let backend = TestBackend()
        let journal = TestJournal()
        let identity = DeviceIdentity(vendorID: 0x1532, productID: 0x02D5, locationID: 0x14500000)
        let existing = KeyMapping(source: 4, destination: 5)
        backend.mappings = [existing]
        let tx = MappingTransaction(backend: backend, journal: journal)
        let macMappings = KeyboardMode.windows.mappings

        // 1. 无日志首次应用
        XCTAssertEqual(try tx.reconcile(device: identity, mappings: macMappings), .applied)
        XCTAssertEqual(backend.writes, 1)
        XCTAssertNotNil(journal.value)

        // 2. 硬件已处于目标状态 -> .alreadyApplied，零多余写入
        XCTAssertEqual(try tx.reconcile(device: identity, mappings: macMappings), .alreadyApplied)
        XCTAssertEqual(backend.writes, 1)

        // 3. 设备拔插/重启重置回 original -> 自动清日志并重应用
        backend.mappings = [existing]
        XCTAssertEqual(try tx.reconcile(device: identity, mappings: macMappings), .applied)
        XCTAssertEqual(backend.writes, 2)

        // 4. 规则变更（如新增 CapsLock->Esc）-> 先恢复再重应用
        let updatedMappings = macMappings + [KeyMapping(source: 0x39, destination: 0x29)]
        XCTAssertEqual(try tx.reconcile(device: identity, mappings: updatedMappings), .applied)
        XCTAssertEqual(backend.writes, 4) // restore + apply
        XCTAssertEqual(Set(backend.mappings).count, 6)

        // 5. 外部程序修改了键位 -> 抛出 .changedExternally 且不覆盖
        backend.mappings = [KeyMapping(source: 0x3A, destination: 0x3B)]
        XCTAssertThrowsError(try tx.reconcile(device: identity, mappings: updatedMappings)) { error in
            XCTAssertEqual(error as? MappingTransactionError, .changedExternally)
        }
        XCTAssertEqual(backend.writes, 4)
    }

    func testConfigurationPersistsRememberedKeyboardAndIconVisibilityWithDefaults() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("configuration.json")
        let store = ConfigurationStore(url: url)

        var config = Configuration()
        config.singleKeyMappingEnabled = true
        config.showMenuBarIcon = false
        config.showDockIcon = true
        try store.save(config)

        let loaded = try store.load()
        XCTAssertTrue(loaded.singleKeyMappingEnabled)
        XCTAssertFalse(loaded.showMenuBarIcon)
        XCTAssertTrue(loaded.showDockIcon)
        XCTAssertEqual(loaded, config)

        let legacyV3JSON = """
        {
          "schemaVersion": 3,
          "onboardingComplete": true
        }
        """
        try Data(legacyV3JSON.utf8).write(to: url)
        let migrated = try store.load()
        XCTAssertFalse(migrated.singleKeyMappingEnabled)
        XCTAssertTrue(migrated.showMenuBarIcon)
        XCTAssertFalse(migrated.showDockIcon)
    }

    func testRecommendedOverrideResolutionsAreStreamlinedAcross1K2K3KAndUltrawide() {
        let recs1K = HiDPICalculator.recommendedOverrideResolutions(nativePixelWidth: 1920, nativePixelHeight: 1080)
        XCTAssertEqual(recs1K, [
            CustomLogicalResolution(width: 1920, height: 1080),
            CustomLogicalResolution(width: 1600, height: 900)
        ])

        let recs2K = HiDPICalculator.recommendedOverrideResolutions(nativePixelWidth: 2560, nativePixelHeight: 1440)
        XCTAssertEqual(recs2K, [
            CustomLogicalResolution(width: 2560, height: 1440),
            CustomLogicalResolution(width: 2048, height: 1152),
            CustomLogicalResolution(width: 1920, height: 1080)
        ])
        XCTAssertFalse(recs2K.contains(CustomLogicalResolution(width: 2528, height: 1422)))

        let recs3K = HiDPICalculator.recommendedOverrideResolutions(nativePixelWidth: 3000, nativePixelHeight: 2000)
        XCTAssertEqual(recs3K.first, CustomLogicalResolution(width: 3000, height: 2000))
        XCTAssertLessThanOrEqual(recs3K.count, 4)

        let recsUW = HiDPICalculator.recommendedOverrideResolutions(nativePixelWidth: 3440, nativePixelHeight: 1440)
        XCTAssertEqual(recsUW.first, CustomLogicalResolution(width: 3440, height: 1440))
        XCTAssertTrue(recsUW.contains { $0.width <= 3072 && $0.width >= 2560 })
        XCTAssertLessThanOrEqual(recsUW.count, 4)
    }

    func testResolveNativePixelsFallbackIgnoresInjectedOverrideBacking() {
        let injectedHiDPI = DisplayModeDescriptor(logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60)
        let injected5KLoDPI = DisplayModeDescriptor(logicalWidth: 5120, logicalHeight: 2880, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60)
        let native2KLoDPI = DisplayModeDescriptor(logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 144)

        let resolved = HiDPICalculator.resolveNativePixelsFallback(
            modes: [injected5KLoDPI, injectedHiDPI, native2KLoDPI],
            overrideBackedLogicalSizes: [CustomLogicalResolution(width: 2560, height: 1440)],
            fallbackMode: injected5KLoDPI
        )
        XCTAssertEqual(resolved.width, 2560)
        XCTAssertEqual(resolved.height, 1440)
    }

    func testDisplayModeSelectorAcceptsAppleSiliconZeroHzMatchesSDRDepthAndStepsDown() {
        let interlaced = DisplayModeCandidate(modeNumber: 1, logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 144, scale: 2.0, depth: 8, flags: DisplayModeSelector.interlacedModeFlag)
        let stretched = DisplayModeCandidate(modeNumber: 2, logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 144, scale: 2.0, depth: 8, flags: DisplayModeSelector.stretchedModeFlag)
        let loDPI = DisplayModeCandidate(modeNumber: 3, logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 144, scale: 1.0, depth: 8, flags: 0)
        let zeroHzSDR = DisplayModeCandidate(modeNumber: 4, logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 0, scale: 2.0, depth: 8, flags: 0)
        let sixtyHzSDR = DisplayModeCandidate(modeNumber: 5, logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60, scale: 2.0, depth: 8, flags: 0)
        let wrongDepth120Hz = DisplayModeCandidate(modeNumber: 6, logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 120, scale: 2.0, depth: 4, flags: 0)

        let ranked = DisplayModeSelector.rankedHiDPICandidates(
            modes: [interlaced, stretched, loDPI, wrongDepth120Hz, zeroHzSDR, sixtyHzSDR],
            targetLogicalWidth: 2560,
            targetLogicalHeight: 1440,
            preferredRefreshRate: 144,
            preferredDepth: 8,
            validRefreshRatesHz: [60, 120, 144]
        )

        XCTAssertEqual(ranked.map(\.modeNumber), [5, 4, 6])
        XCTAssertTrue(ranked.contains { $0.modeNumber == 4 && $0.refreshRate == 0 })
    }

    func testModeSwitchVerificationDetectsOversizedLoDPIAcrossResolutions() {
        let bad2KAs5K = DisplayModeDescriptor(logicalWidth: 5120, logicalHeight: 2880, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60)
        XCTAssertFalse(ModeSwitchVerification.matches(actual: bad2KAs5K, expectedLogicalWidth: 2560, expectedLogicalHeight: 1440, requireHiDPI: true))
        XCTAssertTrue(ModeSwitchVerification.isOversizedLoDPI(actualLogicalWidth: 5120, actualLogicalHeight: 2880, nativePixelWidth: 2560, nativePixelHeight: 1440, isHiDPI: false))

        XCTAssertTrue(ModeSwitchVerification.isOversizedLoDPI(actualLogicalWidth: 3840, actualLogicalHeight: 2160, nativePixelWidth: 1920, nativePixelHeight: 1080, isHiDPI: false))
        XCTAssertTrue(ModeSwitchVerification.isOversizedLoDPI(actualLogicalWidth: 6000, actualLogicalHeight: 4000, nativePixelWidth: 3000, nativePixelHeight: 2000, isHiDPI: false))

        let crisp2K = DisplayModeDescriptor(logicalWidth: 2560, logicalHeight: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60)
        XCTAssertTrue(ModeSwitchVerification.matches(actual: crisp2K, expectedLogicalWidth: 2560, expectedLogicalHeight: 1440, requireHiDPI: true))
        XCTAssertFalse(ModeSwitchVerification.isOversizedLoDPI(actualLogicalWidth: 2560, actualLogicalHeight: 1440, nativePixelWidth: 2560, nativePixelHeight: 1440, isHiDPI: true))
    }

    func testKeyboardAutoStartMigrationAndLocationIDDriftReconcile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        // 模拟旧版配置（preferredMode == "windows" 且已选设备，但尚未写入 singleKeyMappingEnabled 字段）
        let legacyJSON = """
        {
          "schemaVersion": 3,
          "preferredMode": "windows",
          "onboardingComplete": true,
          "selectedDevice": {
            "vendorID": 5426,
            "productID": 725,
            "locationID": 100
          }
        }
        """
        try Data(legacyJSON.utf8).write(to: configURL)
        let migrated = try ConfigurationStore(url: configURL).load()
        XCTAssertTrue(migrated.singleKeyMappingEnabled)

        // 模拟重启或接收器重连后 LocationID 从 100 漂移到 200，旧日志清理并在新端口无感重建
        let oldIdentity = DeviceIdentity(vendorID: 5426, productID: 725, locationID: 100)
        let newIdentity = DeviceIdentity(vendorID: 5426, productID: 725, locationID: 200)
        XCTAssertTrue(oldIdentity.matchesVendorProduct(newIdentity))

        final class PerDeviceTestBackend: DeviceMappingBackend {
            var mappingsByDevice: [DeviceIdentity: [KeyMapping]] = [:]
            func read(device: DeviceIdentity) throws -> [KeyMapping] {
                mappingsByDevice[device] ?? []
            }
            func write(device: DeviceIdentity, mappings: [KeyMapping]) throws {
                mappingsByDevice[device] = mappings
            }
        }

        let backend = PerDeviceTestBackend()
        let journal = TestJournal()
        let tx = MappingTransaction(backend: backend, journal: journal)
        try tx.apply(device: oldIdentity, mappings: KeyboardMode.windows.mappings)

        let outcome = try tx.reconcile(
            device: newIdentity,
            mappings: KeyboardMode.windows.mappings,
            onlineIdentities: [newIdentity]
        )
        XCTAssertEqual(outcome, .applied)
        XCTAssertEqual(try journal.load()?.device, newIdentity)
        XCTAssertEqual(try backend.read(device: newIdentity).count, KeyboardMode.windows.mappings.count)
    }

    func testExtendedColorTemperatureMathContrastGainAndRGBChannels() {
        let neutral = ColorTemperatureMath.buildGammaLUT(
            entries: 256,
            brightness: 1.0,
            contrast: 0.0,
            gain: 1.0,
            gamma: 1.0,
            gammaRGB: RGBGain(red: 1.0, green: 1.0, blue: 1.0),
            gainRGB: RGBGain(red: 1.0, green: 1.0, blue: 1.0),
            kelvin: ColorTemperatureMath.neutralKelvin,
            ambientTrueToneGain: RGBGain(red: 1.0, green: 1.0, blue: 1.0)
        )
        XCTAssertTrue(neutral.isIdentity)

        let tuned = ColorTemperatureMath.buildGammaLUT(
            entries: 256,
            brightness: 0.9,
            contrast: 0.25,
            gain: 1.0,
            gamma: 1.1,
            gammaRGB: RGBGain(red: 1.1, green: 1.0, blue: 0.9),
            gainRGB: RGBGain(red: 1.15, green: 1.0, blue: 0.8),
            kelvin: 5000,
            ambientTrueToneGain: RGBGain(red: 1.0, green: 0.96, blue: 0.88)
        )
        XCTAssertFalse(tuned.isIdentity)
        XCTAssertGreaterThan(tuned.red[200], tuned.blue[200])
        XCTAssertTrue(tuned.red.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
        XCTAssertTrue(tuned.blue.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
    }

    func testColorPipelineEngineEyeCareScheduleCrossMidnightAndTrueTone() {
        let schedule = EyeCareSchedulePreference(
            enabled: true,
            scheduleEnabled: true,
            startHour: 21,
            startMinute: 0,
            endHour: 7,
            endMinute: 0,
            transitionMinutes: 30,
            targetKelvin: 3800,
            blueLightSoftening: 0.2
        )

        XCTAssertEqual(EyeCareMath.blendWeight(schedule: schedule, atMinutesSinceMidnight: 14 * 60), 0.0, accuracy: 0.0001)
        XCTAssertEqual(EyeCareMath.blendWeight(schedule: schedule, atMinutesSinceMidnight: 21 * 60 + 15), 0.5, accuracy: 0.0001)
        XCTAssertEqual(EyeCareMath.blendWeight(schedule: schedule, atMinutesSinceMidnight: 23 * 60), 1.0, accuracy: 0.0001)
        XCTAssertEqual(EyeCareMath.blendWeight(schedule: schedule, atMinutesSinceMidnight: 2 * 60), 1.0, accuracy: 0.0001)

        let warmAmbient = AmbientLightReading.fromRGB(meanR: 0.65, meanG: 0.45, meanB: 0.25)
        XCTAssertLessThan(warmAmbient.estimatedKelvin, 5500)
        let ttGain = AmbientAdaptationMath.trueToneRGBGain(reading: warmAmbient, strength: 0.8)
        XCTAssertGreaterThan(ttGain.red, ttGain.blue)

        // 亮度死区保护：微小波动不应触发频繁亮度写盘
        let held = AmbientAdaptationMath.recommendedBrightness(luma: 0.5, currentBrightness: 0.72, sensitivity: 1.0, deadband: 0.05)
        XCTAssertEqual(held, 0.72, accuracy: 0.0001)
    }

    func testColorPipelineEnginePerAppAccuratePassthroughAndCustomOverride() {
        var displayPref = DisplayPreference()
        displayPref.colorAdjustEnabled = true
        displayPref.colorTemperatureKelvin = 5000

        let eyeCare = EyeCareSchedulePreference(enabled: true, scheduleEnabled: false, targetKelvin: 3800)
        let ambientPref = AmbientCameraPreference(enabled: true, autoBrightnessEnabled: true, trueToneEnabled: true, trueToneStrength: 0.8)
        let ambientReading = AmbientLightReading.fromRGB(meanR: 0.7, meanG: 0.5, meanB: 0.3)

        let rules = [
            PerAppColorRule(
                bundleID: "com.apple.FinalCut",
                appName: "Final Cut Pro",
                enabled: true,
                mode: .colorAccuratePassthrough,
                iccProfilePath: "/Library/ColorSync/Profiles/DisplayP3.icc"
            ),
            PerAppColorRule(
                bundleID: "com.microsoft.VSCode",
                appName: "VS Code",
                enabled: true,
                mode: .custom,
                colorTemperatureKelvin: 4200,
                brightnessOffset: -0.1,
                imageAdjustment: ImageAdjustmentPreference(contrast: 0.1)
            )
        ]

        let accurateOutput = ColorPipelineEngine.resolve(
            displayPreference: displayPref,
            effectiveSoftwareBrightness: 1.0,
            eyeCare: eyeCare,
            ambientCamera: ambientPref,
            ambientReading: ambientReading,
            frontmostBundleID: "com.apple.FinalCut",
            perAppRules: rules
        )
        XCTAssertEqual(accurateOutput.kelvin, ColorTemperatureMath.neutralKelvin, accuracy: 0.1)
        XCTAssertEqual(accurateOutput.ambientTrueToneGain, RGBGain(red: 1.0, green: 1.0, blue: 1.0))
        XCTAssertEqual(accurateOutput.preferredICCPath, "/Library/ColorSync/Profiles/DisplayP3.icc")
        XCTAssertEqual(accurateOutput.source, .appAccurate(appName: "Final Cut Pro"))

        let customOutput = ColorPipelineEngine.resolve(
            displayPreference: displayPref,
            effectiveSoftwareBrightness: 1.0,
            eyeCare: eyeCare,
            ambientCamera: ambientPref,
            ambientReading: ambientReading,
            frontmostBundleID: "com.microsoft.VSCode",
            perAppRules: rules
        )
        XCTAssertEqual(customOutput.kelvin, 4200, accuracy: 0.1)
        XCTAssertEqual(customOutput.contrast, 0.1, accuracy: 0.001)
        XCTAssertEqual(customOutput.source, .appCustom(appName: "VS Code"))

        let backgroundOutput = ColorPipelineEngine.resolve(
            displayPreference: displayPref,
            effectiveSoftwareBrightness: 1.0,
            eyeCare: eyeCare,
            ambientCamera: ambientPref,
            ambientReading: ambientReading,
            frontmostBundleID: "com.apple.Safari",
            perAppRules: rules
        )
        XCTAssertEqual(backgroundOutput.source, .eyeCareAndTrueTone)
        XCTAssertEqual(backgroundOutput.kelvin, 3800, accuracy: 1.0)
    }

    func testMiniMaxRecommendationJSONParsingAndSafetyClamping() throws {
        let prompt = MiniMaxColorProtocol.buildUserPrompt(
            displayName: "4K Monitor",
            nativeResolution: "3840 × 2160",
            currentBrightness: 0.72,
            frontmostAppName: "Xcode",
            ambientReading: AmbientLightReading.fromRGB(meanR: 0.5, meanG: 0.45, meanB: 0.35),
            userIntent: "深夜写代码护眼"
        )
        XCTAssertTrue(prompt.contains("Xcode"))
        XCTAssertTrue(prompt.contains("深夜写代码护眼"))

        let wrappedJSON = """
        ```json
        {
          "brightness": 1.6,
          "colorTemperatureKelvin": 1500,
          "contrast": 0.9,
          "gamma": 0.1,
          "gainRed": 1.05,
          "gainGreen": 0.98,
          "gainBlue": 0.85,
          "rationale": "降低色温并柔和蓝光适合夜间长时间编程。"
        }
        ```
        """
        let parsed = try MiniMaxColorProtocol.parseRecommendation(fromAssistantContent: wrappedJSON)
        XCTAssertEqual(parsed.brightness, 1.0, accuracy: 0.0001)
        XCTAssertEqual(parsed.colorTemperatureKelvin, ColorTemperatureMath.minKelvin, accuracy: 0.0001)
        XCTAssertEqual(parsed.contrast, 0.5, accuracy: 0.0001)
        XCTAssertEqual(parsed.gamma, 0.5, accuracy: 0.0001)
        XCTAssertEqual(parsed.gainBlue, 0.85, accuracy: 0.0001)
    }

    func testCIEBradfordColorTemperatureNeutralWarmAndNoColdClip() {
        let neutral = ColorTemperatureMath.rgbGain(forKelvin: 6500)
        XCTAssertEqual(neutral.red, 1.0, accuracy: 0.0001)
        XCTAssertEqual(neutral.green, 1.0, accuracy: 0.0001)
        XCTAssertEqual(neutral.blue, 1.0, accuracy: 0.0001)

        let warm = ColorTemperatureMath.rgbGain(forKelvin: 4500)
        XCTAssertEqual(warm.red, 1.0, accuracy: 0.0001)
        XCTAssertGreaterThan(warm.green, 0.78)
        XCTAssertGreaterThan(warm.green, warm.blue)

        let cool = ColorTemperatureMath.rgbGain(forKelvin: 8000)
        XCTAssertEqual(cool.blue, 1.0, accuracy: 0.0001)
        XCTAssertGreaterThan(cool.red, 0.82)
    }

    func testGammaLUTComposeOverVCGTAndInterpolation() {
        let count = 256
        let vcgtR = (0..<count).map { powf(Float($0) / Float(count - 1), 1.15) }
        let vcgtG = (0..<count).map { powf(Float($0) / Float(count - 1), 1.05) }
        let vcgtB = (0..<count).map { powf(Float($0) / Float(count - 1), 0.95) }
        let baseline = GammaLUT(red: vcgtR, green: vcgtG, blue: vcgtB, isIdentity: false)

        let identity = GammaLUT.identity(entries: count)
        XCTAssertEqual(identity.composed(over: baseline), baseline)

        let warmLUT = ColorTemperatureMath.buildGammaLUT(entries: count, brightness: 0.85, kelvin: 4800)
        let composed = warmLUT.composed(over: baseline)
        XCTAssertFalse(composed.isIdentity)
        XCTAssertGreaterThan(composed.red[200], composed.blue[200])
        for i in 1..<count {
            XCTAssertGreaterThanOrEqual(composed.red[i], composed.red[i - 1])
            XCTAssertGreaterThanOrEqual(composed.blue[i], composed.blue[i - 1])
        }

        let mid = GammaLUT.interpolated(from: identity, to: warmLUT, progress: 0.5)
        XCTAssertEqual(Double(mid.blue[200]), (Double(identity.blue[200]) + Double(warmLUT.blue[200])) * 0.5, accuracy: 0.005)
    }

    func testNOAASolarScheduleZhengzhouWinterAndSummer() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        let winterNoon = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12, minute: 0))!
        let winterSched = SolarLightingEngine.schedule(
            for: winterNoon,
            cityName: "郑州",
            latitude: SolarCityPreset.zhengzhou.latitude,
            longitude: SolarCityPreset.zhengzhou.longitude,
            calendar: cal
        )
        XCTAssertEqual(winterSched.phase, .daylight)
        XCTAssertEqual(winterSched.nightBlend, 0.0, accuracy: 0.001)
        XCTAssertTrue((17 * 60 + 5 ... 17 * 60 + 25).contains(Int(winterSched.sunsetMinutes.rounded())))
        XCTAssertTrue((17 * 60 + 35 ... 17 * 60 + 55).contains(Int(winterSched.civilDuskMinutes.rounded())))

        let winterNight = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 19, minute: 30))!
        let nightTarget = SolarLightingEngine.lightingTarget(for: winterNight, location: SolarLocationPreference(), calendar: cal)
        XCTAssertEqual(nightTarget.schedule.phase, .night)
        XCTAssertEqual(nightTarget.schedule.nightBlend, 1.0, accuracy: 0.001)
        XCTAssertLessThanOrEqual(nightTarget.maxSafeKelvin, 5800.0)

        let summerNoon = cal.date(from: DateComponents(year: 2026, month: 6, day: 21, hour: 12, minute: 0))!
        let summerSched = SolarLightingEngine.schedule(
            for: summerNoon,
            cityName: "郑州",
            latitude: SolarCityPreset.zhengzhou.latitude,
            longitude: SolarCityPreset.zhengzhou.longitude,
            calendar: cal
        )
        XCTAssertTrue((19 * 60 + 35 ... 19 * 60 + 58).contains(Int(summerSched.sunsetMinutes.rounded())))
    }

    func testAmbientCalibrationHysteresisAndFourStatePipelineWithAIAnchor() {
        // 1. 摄像头中性校准归中
        let profile = CameraCalibrationProfile(
            cameraUniqueID: "usb-cam",
            gainR: 1.15,
            gainG: 1.05,
            gainB: 0.85,
            referenceLuma: 0.5
        )
        let calibrated = AmbientLightReading.fromRGB(meanR: 0.48, meanG: 0.52, meanB: 0.65, calibration: profile)
        XCTAssertTrue(calibrated.isCalibrated)
        XCTAssertLessThanOrEqual(calibrated.estimatedKelvin, 6600)

        // 2. 滞回状态机：小抖动忽略、连续二次越界触发、剧变直通
        var hysteresis = AmbientHysteresisState()
        let r0 = AmbientLightReading(luma: 0.50, meanR: 0.5, meanG: 0.5, meanB: 0.5, estimatedKelvin: 6000)
        XCTAssertTrue(hysteresis.ingest(r0).didChange)
        let smallJitter = AmbientLightReading(luma: 0.55, meanR: 0.5, meanG: 0.5, meanB: 0.52, estimatedKelvin: 6180)
        XCTAssertFalse(hysteresis.ingest(smallJitter).didChange)
        let drift1 = AmbientLightReading(luma: 0.50, meanR: 0.55, meanG: 0.5, meanB: 0.42, estimatedKelvin: 5550)
        XCTAssertFalse(hysteresis.ingest(drift1).didChange)
        let drift2 = AmbientLightReading(luma: 0.50, meanR: 0.55, meanG: 0.5, meanB: 0.42, estimatedKelvin: 5500)
        XCTAssertTrue(hysteresis.ingest(drift2).didChange)
        let bigJump = AmbientLightReading(luma: 0.82, meanR: 0.8, meanG: 0.8, meanB: 0.8, estimatedKelvin: 6200)
        XCTAssertTrue(hysteresis.ingest(bigJump).didChange)

        // 3. 四态融合：AI 锚点下环境未偏离时不双重叠乘
        var pref = DisplayPreference()
        pref.colorAdjustEnabled = true
        pref.colorTemperatureKelvin = 5200
        let anchor = AIAdaptationAnchor(
            displayStorageKey: "disp",
            targetBrightness: 0.6,
            targetKelvin: 5200,
            anchorAmbientLuma: 0.50,
            anchorAmbientKelvin: 5800
        )
        let ambientPref = AmbientCameraPreference(enabled: true, trueToneEnabled: true, trueToneStrength: 0.8)
        let sameEnv = AmbientLightReading(luma: 0.50, meanR: 0.5, meanG: 0.5, meanB: 0.48, estimatedKelvin: 5800, isCalibrated: true)
        let out = ColorPipelineEngine.resolve(
            displayPreference: pref,
            effectiveSoftwareBrightness: 1.0,
            eyeCare: EyeCareSchedulePreference(enabled: false),
            ambientCamera: ambientPref,
            ambientReading: sameEnv,
            frontmostBundleID: nil,
            perAppRules: [],
            solarLocation: SolarLocationPreference(enabled: false),
            aiAnchor: anchor
        )
        XCTAssertEqual(out.ambientTrueToneGain, RGBGain(red: 1.0, green: 1.0, blue: 1.0))
        XCTAssertEqual(out.source, .aiAnchoredTrueTone)
    }

    func testMouseScrollHighPrecisionMouseModifierZoomSubpixelAndShiftDirection() {
        let pref = MouseScrollPreference(
            enabled: true,
            reverseVertical: true,
            reverseHorizontal: false,
            smoothScrolling: true,
            stepSize: 32,
            smoothDurationMs: 220,
            speedMultiplier: 1.0,
            shiftHorizontalScroll: true
        )

        // 有 scrollPhase 的真触控板放行
        let realTrackpad = MouseScrollInput(
            deltaY: -2,
            deltaX: 0,
            isContinuous: true,
            isShiftPressed: false,
            frontmostBundleID: nil,
            scrollPhase: 2,
            momentumPhase: 0,
            pointDeltaX: 0,
            pointDeltaY: -12
        )
        XCTAssertEqual(MouseScrollEngine.decide(input: realTrackpad, preference: pref), .passthrough)

        // 无相位标志的高精度外接连续鼠标必须被接管并按像素反转
        let highResMouse = MouseScrollInput(
            deltaY: 1,
            deltaX: 0,
            isContinuous: true,
            isShiftPressed: false,
            frontmostBundleID: nil,
            scrollPhase: 0,
            momentumPhase: 0,
            pointDeltaX: 0,
            pointDeltaY: 15
        )
        XCTAssertEqual(MouseScrollEngine.decide(input: highResMouse, preference: pref), .smoothImpulse(deltaX: 0, deltaY: -15))

        // Cmd/Ctrl 缩放保护放行
        let zoomEvent = MouseScrollInput(
            deltaY: 2,
            deltaX: 0,
            isContinuous: false,
            isShiftPressed: false,
            frontmostBundleID: nil,
            isZoomModifierPressed: true
        )
        XCTAssertEqual(MouseScrollEngine.decide(input: zoomEvent, preference: pref), .passthrough)

        // 亚像素余数累积器总整数位移守恒
        var state = SmoothScrollState()
        state.addImpulse(dx: 0, dy: 25)
        var intSum: Int32 = 0
        for _ in 0..<150 {
            let s = state.step(dt: 0.012, durationMs: 220)
            intSum += s.emitIntY
            if s.isFinished { break }
        }
        XCTAssertEqual(intSum, 25)
    }
}
extension CoreTests {
    func testMacThermalClassifierDetectsAllMacBookAirVariantsAndFanlessHosts() {
        // Intel MacBook Air
        let intelAir = MacThermalClassifier.classify(modelIdentifier: "MacBookAir9,1", productName: "MacBook Air", fanCount: 1)
        XCTAssertEqual(intelAir, .macBookAirReadOnly(modelDisplay: "MacBook Air"))
        XCTAssertFalse(intelAir.isFanControlSupported)
        XCTAssertTrue(intelAir.isMacBookAir)

        // M1 / M2 / M3 / M4 / M5 Apple Silicon Air
        for id in ["MacBookAir10,1", "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13", "Mac16,12", "Mac16,13", "Mac17,3", "Mac17,4"] {
            let cap = MacThermalClassifier.classify(modelIdentifier: id, productName: nil, fanCount: 0)
            XCTAssertTrue(cap.isMacBookAir, "Expected \(id) to classify as MacBook Air")
            XCTAssertFalse(cap.isFanControlSupported)
        }

        // 未来新款仅靠 productName 含 "Air" 识别
        let futureAir = MacThermalClassifier.classify(modelIdentifier: "Mac19,8", productName: "MacBook Air (15-inch, M6)", fanCount: 0)
        XCTAssertTrue(futureAir.isMacBookAir)
        XCTAssertFalse(futureAir.isFanControlSupported)

        // MacBook Pro (Mac15,7) 带 2 风扇支持控制
        let pro = MacThermalClassifier.classify(modelIdentifier: "Mac15,7", productName: "MacBook Pro (16-inch, Nov 2023)", fanCount: 2)
        XCTAssertEqual(pro, .supported(fanCount: 2))
        XCTAssertTrue(pro.isFanControlSupported)
        XCTAssertFalse(pro.isMacBookAir)

        // 非 Air 但无风扇
        let fanlessOther = MacThermalClassifier.classify(modelIdentifier: "Mac15,7", productName: "Custom Host", fanCount: 0)
        XCTAssertEqual(fanlessOther, .noFansDetected(modelDisplay: "Custom Host"))
        XCTAssertFalse(fanlessOther.isFanControlSupported)
    }

    func testFanControlCurveMathInterpolationClampingAndSafetyOverrides() {
        let minRPM = 1350.0
        let maxRPM = 5350.0

        // 自动模式不产生目标转速
        XCTAssertNil(
            FanControlCurveMath.computeTargetRPM(
                mode: .auto,
                minRPM: minRPM,
                maxRPM: maxRPM,
                sensorTempC: 70,
                maxCoreTempC: 70
            ).targetRPM
        )

        // 恒定转速钳位
        let clampedLow = FanControlCurveMath.computeTargetRPM(
            mode: .constant(rpm: 200),
            minRPM: minRPM,
            maxRPM: maxRPM,
            sensorTempC: nil,
            maxCoreTempC: 50
        )
        XCTAssertEqual(clampedLow.targetRPM, minRPM)

        let clampedHigh = FanControlCurveMath.computeTargetRPM(
            mode: .constant(rpm: 9999),
            minRPM: minRPM,
            maxRPM: maxRPM,
            sensorTempC: nil,
            maxCoreTempC: 50
        )
        XCTAssertEqual(clampedHigh.targetRPM, maxRPM)

        // 传感器线性温控插值（关闭低温停转时低于起转温度维持最低转速）
        let linearCurve = FanControlMode.sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 40, maxTempC: 80, curve: .linear, stopBelowStart: false)
        XCTAssertEqual(
            FanControlCurveMath.computeTargetRPM(mode: linearCurve, minRPM: minRPM, maxRPM: maxRPM, sensorTempC: 35, maxCoreTempC: 35).targetRPM,
            minRPM
        )
        XCTAssertEqual(
            FanControlCurveMath.computeTargetRPM(mode: linearCurve, minRPM: minRPM, maxRPM: maxRPM, sensorTempC: 60, maxCoreTempC: 60).targetRPM,
            3350
        )
        XCTAssertEqual(
            FanControlCurveMath.computeTargetRPM(mode: linearCurve, minRPM: minRPM, maxRPM: maxRPM, sensorTempC: 85, maxCoreTempC: 85).targetRPM,
            maxRPM
        )

        // 渐进护扇曲线：达到起转温度严格从最低速起步，微超起转温度仅微升而非骤升至 2000+ RPM
        let progCurve = FanControlMode.sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 45, maxTempC: 80, curve: .progressive, stopBelowStart: true)
        XCTAssertEqual(
            FanControlCurveMath.computeTargetRPM(mode: progCurve, minRPM: minRPM, maxRPM: maxRPM, sensorTempC: 45, maxCoreTempC: 45, wasEngaged: false).targetRPM,
            minRPM
        )
        let mildWarm = FanControlCurveMath.computeTargetRPM(mode: progCurve, minRPM: minRPM, maxRPM: maxRPM, sensorTempC: 49, maxCoreTempC: 49, wasEngaged: true).targetRPM ?? 0
        XCTAssertLessThan(mildWarm, 1500)
        // 中点 t = 0.5 -> t^2 = 0.25 -> 1350 + 0.25 * 4000 = 2350
        XCTAssertEqual(
            FanControlCurveMath.computeTargetRPM(mode: progCurve, minRPM: minRPM, maxRPM: maxRPM, sensorTempC: 62.5, maxCoreTempC: 62.5, wasEngaged: true).targetRPM,
            2350
        )
        XCTAssertEqual(
            FanControlCurveMath.computeTargetRPM(mode: progCurve, minRPM: minRPM, maxRPM: maxRPM, sensorTempC: 80, maxCoreTempC: 80, wasEngaged: true).targetRPM,
            maxRPM
        )

        // 温度区间至少保持 5°C 跨度
        let norm = FanControlCurveMath.normalizeTempBounds(startTempC: 79, maxTempC: 80)
        XCTAssertGreaterThanOrEqual(norm.max - norm.start, FanControlCurveMath.minTempSpanC)

        // 核心 >= 98°C 触发过热全速保护
        let overheat = FanControlCurveMath.computeTargetRPM(
            mode: .constant(rpm: 1500),
            minRPM: minRPM,
            maxRPM: maxRPM,
            sensorTempC: 45,
            maxCoreTempC: 98
        )
        XCTAssertEqual(overheat.targetRPM, maxRPM)
        XCTAssertTrue(overheat.isSafetyOverride)

        // 传感器连续 3 次失效触发全速保护
        let sensorFail = FanControlCurveMath.computeTargetRPM(
            mode: linearCurve,
            minRPM: minRPM,
            maxRPM: maxRPM,
            sensorTempC: nil,
            maxCoreTempC: 55,
            sensorFailureTicks: 3
        )
        XCTAssertEqual(sensorFail.targetRPM, maxRPM)
        XCTAssertTrue(sensorFail.isSafetyOverride)
    }

    func testFanControlSoftRampLimiterAndLegacySensorModeDecoding() throws {
        let minRPM = 1350.0
        let maxRPM = 5350.0

        // 提速受 200 RPM 限幅，多步收敛至目标值
        let up1 = FanControlCurveMath.stepTowardTargetRPM(currentRPM: 1350, targetRPM: 2500, minRPM: minRPM, maxRPM: maxRPM, isSafetyOverride: false)
        XCTAssertEqual(up1, 1550)
        let up2 = FanControlCurveMath.stepTowardTargetRPM(currentRPM: up1, targetRPM: 2500, minRPM: minRPM, maxRPM: maxRPM, isSafetyOverride: false)
        XCTAssertEqual(up2, 1750)

        // 降速受 150 RPM 限幅，且最终精准收敛至 minRPM
        let down1 = FanControlCurveMath.stepTowardTargetRPM(currentRPM: 2000, targetRPM: 1350, minRPM: minRPM, maxRPM: maxRPM, isSafetyOverride: false)
        XCTAssertEqual(down1, 1850)
        var cur = down1
        for _ in 0..<10 {
            cur = FanControlCurveMath.stepTowardTargetRPM(currentRPM: cur, targetRPM: 1350, minRPM: minRPM, maxRPM: maxRPM, isSafetyOverride: false)
        }
        XCTAssertEqual(cur, 1350)

        // 安全接管直接跳至目标满速
        let emergency = FanControlCurveMath.stepTowardTargetRPM(currentRPM: 1350, targetRPM: maxRPM, minRPM: minRPM, maxRPM: maxRPM, isSafetyOverride: true)
        XCTAssertEqual(emergency, maxRPM)

        // 不含 curve 与 stopBelowStart 字段的旧版 sensorBased JSON 兼容解码为 .progressive + stopBelowStart=true
        let legacyJSON = """
        {
          "kind": "sensorBased",
          "sensorID": "cpu_avg",
          "startTempC": 45,
          "maxTempC": 80
        }
        """
        let decoded = try JSONDecoder().decode(FanControlMode.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded, .sensorBased(sensorID: "cpu_avg", startTempC: 45, maxTempC: 80, curve: .progressive, stopBelowStart: true))
    }

    func testFanControlZeroRPMStandbyAndHysteresis() {
        let minRPM = 1350.0
        let maxRPM = 5350.0
        let mode = FanControlMode.sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 45, maxTempC: 80, curve: .progressive, stopBelowStart: true)

        // 低于起转温度（如 35°C < 45°C）且未开启：保持停转待机（nil targetRPM）
        let belowIdle = FanControlCurveMath.computeTargetRPM(
            mode: mode,
            minRPM: minRPM,
            maxRPM: maxRPM,
            sensorTempC: 35,
            maxCoreTempC: 35,
            wasEngaged: false
        )
        XCTAssertNil(belowIdle.targetRPM)
        XCTAssertTrue(belowIdle.isStandbyBelowStart)

        // 达到起转温度 45°C：从最低转速起步
        let engagedAtStart = FanControlCurveMath.computeTargetRPM(
            mode: mode,
            minRPM: minRPM,
            maxRPM: maxRPM,
            sensorTempC: 45,
            maxCoreTempC: 45,
            wasEngaged: false
        )
        XCTAssertEqual(engagedAtStart.targetRPM, minRPM)
        XCTAssertFalse(engagedAtStart.isStandbyBelowStart)

        // 已开启后小幅回落至 43.5°C（处于 3°C 迟滞带 42..45°C 内）：维持最低转速，避免边界频繁启停
        let inHysteresis = FanControlCurveMath.computeTargetRPM(
            mode: mode,
            minRPM: minRPM,
            maxRPM: maxRPM,
            sensorTempC: 43.5,
            maxCoreTempC: 43.5,
            wasEngaged: true
        )
        XCTAssertEqual(inHysteresis.targetRPM, minRPM)
        XCTAssertFalse(inHysteresis.isStandbyBelowStart)

        // 降温至 42°C（<= start - 3°C）：退出接管并停转
        let cooledDown = FanControlCurveMath.computeTargetRPM(
            mode: mode,
            minRPM: minRPM,
            maxRPM: maxRPM,
            sensorTempC: 42,
            maxCoreTempC: 42,
            wasEngaged: true
        )
        XCTAssertNil(cooledDown.targetRPM)
        XCTAssertTrue(cooledDown.isStandbyBelowStart)

        // 紧急过热保护优先于低温停转
        let overheat = FanControlCurveMath.computeTargetRPM(
            mode: mode,
            minRPM: minRPM,
            maxRPM: maxRPM,
            sensorTempC: 35,
            maxCoreTempC: 98,
            wasEngaged: false
        )
        XCTAssertEqual(overheat.targetRPM, maxRPM)
        XCTAssertTrue(overheat.isSafetyOverride)
        XCTAssertFalse(overheat.isStandbyBelowStart)
    }

    func testFanControlEMASmoothingDeadbandAndSMCEncoding() {
        // EMA 平滑
        let s1 = FanControlCurveMath.smoothTemperature(previous: nil, current: 50)
        XCTAssertEqual(s1, 50)
        let s2 = FanControlCurveMath.smoothTemperature(previous: s1, current: 60, alpha: 0.35)
        XCTAssertEqual(s2, 53.5, accuracy: 0.001)

        // 死区判断
        XCTAssertTrue(FanControlCurveMath.shouldCommitRPMWrite(targetRPM: 2000, lastAppliedRPM: nil, minRPM: 1350, maxRPM: 5350))
        XCTAssertFalse(FanControlCurveMath.shouldCommitRPMWrite(targetRPM: 2030, lastAppliedRPM: 2000, minRPM: 1350, maxRPM: 5350))
        XCTAssertTrue(FanControlCurveMath.shouldCommitRPMWrite(targetRPM: 2050, lastAppliedRPM: 2000, minRPM: 1350, maxRPM: 5350))
        XCTAssertTrue(FanControlCurveMath.shouldCommitRPMWrite(targetRPM: 1350, lastAppliedRPM: 1370, minRPM: 1350, maxRPM: 5350))

        // flt / fpe2 / sp78 / ui8 / ui16 编解码
        let fltBytes = FanControlCurveMath.encodeSMCRPMValue(rpm: 2400.0, type: "flt ")
        XCTAssertNotNil(fltBytes)
        XCTAssertEqual(FanControlCurveMath.parseSMCFloatValue(type: "flt ", bytes: fltBytes!) ?? 0, 2400.0, accuracy: 0.01)

        let fpe2Bytes = FanControlCurveMath.encodeSMCRPMValue(rpm: 1350.25, type: "fpe2")
        XCTAssertEqual(fpe2Bytes, [0x15, 0x19])
        XCTAssertEqual(FanControlCurveMath.parseSMCFloatValue(type: "fpe2", bytes: fpe2Bytes!) ?? 0, 1350.25, accuracy: 0.01)

        XCTAssertEqual(FanControlCurveMath.parseSMCFloatValue(type: "sp78", bytes: [0x2d, 0x80]) ?? 0, 45.5, accuracy: 0.01)
        XCTAssertEqual(FanControlCurveMath.parseSMCFloatValue(type: "ui8 ", bytes: [2]), 2)
        XCTAssertEqual(FanControlCurveMath.parseSMCFloatValue(type: "ui16", bytes: [0x01, 0x00]), 256)
    }

    func testConfigurationRoundTripWithFanControlAndV3BackwardCompatibility() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("configuration.json")

        // 旧版 v3（无 fanControl 字段）应无损解码出默认温控配置
        let legacyV3 = """
        {
          "schemaVersion": 3,
          "onboardingComplete": true,
          "preferredMode": "unchanged"
        }
        """
        try Data(legacyV3.utf8).write(to: url)
        let store = ConfigurationStore(url: url)
        let loadedLegacy = try store.load()
        XCTAssertEqual(loadedLegacy.fanControl, FanControlPreference())
        XCTAssertTrue(loadedLegacy.fanControl.stopFansBelowStartTemp)

        // 预设遵循全局低温停转/运转开关
        let defaultBalanced = BuiltInFanPreset.balanced.makeFanModes(fanCount: 2)
        XCTAssertEqual(defaultBalanced["0"], .sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 55, maxTempC: 85, curve: .progressive, stopBelowStart: true))
        XCTAssertEqual(defaultBalanced["1"], .sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 55, maxTempC: 85, curve: .progressive, stopBelowStart: true))

        let spinBalanced = BuiltInFanPreset.balanced.makeFanModes(fanCount: 2, stopBelowStart: false)
        XCTAssertEqual(spinBalanced["0"], .sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 55, maxTempC: 85, curve: .progressive, stopBelowStart: false))
        XCTAssertEqual(spinBalanced["1"], .sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 55, maxTempC: 85, curve: .progressive, stopBelowStart: false))

        // 完整往返序列化
        var config = Configuration()
        config.fanControl = FanControlPreference(
            activePresetID: "custom-1",
            fanModes: [
                "0": .sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 42, maxTempC: 78, stopBelowStart: false),
                "1": .constant(rpm: 2800)
            ],
            customPresets: [
                CustomFanPreset(
                    id: "custom-1",
                    name: "编译强冷",
                    fanModes: ["0": .sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 42, maxTempC: 78, stopBelowStart: false)]
                )
            ],
            restoreAutoOnQuit: false,
            showInMenuBarPopover: false,
            stopFansBelowStartTemp: false
        )
        try store.save(config)
        let reloaded = try store.load()
        XCTAssertEqual(reloaded, config)
        XCTAssertFalse(reloaded.fanControl.stopFansBelowStartTemp)
    }
}
