import AppKit
import Foundation

/// Checks the local history file without reading or writing the user's ClipKeep folder.
@MainActor
enum HistoryArchiveSelfTest {
    private static let stamp = Date(timeIntervalSince1970: 1_700_000_000)

    static func run() -> String? {
        let defaultsBefore = UserDefaults.standard.data(forKey: AppSettings.storageKey)
        let userRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClipKeep", isDirectory: true)
        let historyBefore = try? Data(contentsOf: userRoot.appendingPathComponent("history.json"))
        let payloadsBefore = payloadNames(in: userRoot.appendingPathComponent("Payloads", isDirectory: true))

        let checks: [() -> String?] = [
            roundTripTextFilesAndImage,
            deterministicEncoding,
            rejectsBadMagic,
            rejectsFutureVersion,
            exportFormatReadsLegacyAndRejectsUnknown,
            rejectsUnsafePath,
            rejectsTruncation,
            rejectsMissingPayload,
            rejectsNonPNG,
            storeRoundTripReplaceMergeAndTrim,
            sharedPayloadSurvivesRemoval,
            repeatedCopyKeepsImageWhenSaveFails,
            failedHistorySaveKeepsPayload,
            failedLaunchTrimKeepsClip,
            unsafePayloadNameStaysInsidePayloads,
            symlinkPayloadIsNotFollowed,
            containerFitsFullImageHistory,
            historyFileIsCompact,
            historyOmitsUnusedFields,
            copyLeavesClipboardWhenClipIsEmpty,
            ImageCaptureSelfTest.run,
        ]
        for check in checks {
            if let failure = check() {
                return failure
            }
        }

        let defaultsAfter = UserDefaults.standard.data(forKey: AppSettings.storageKey)
        if defaultsBefore != defaultsAfter {
            return "self-test wrote user settings"
        }
        let historyAfter = try? Data(contentsOf: userRoot.appendingPathComponent("history.json"))
        if historyBefore != historyAfter {
            return "self-test wrote the user history"
        }
        let payloadsAfter = payloadNames(in: userRoot.appendingPathComponent("Payloads", isDirectory: true))
        if payloadsBefore != payloadsAfter {
            return "self-test changed user image payloads"
        }
        return nil
    }

    private static func roundTripTextFilesAndImage() -> String? {
        let imageID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let text = sampleItem(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            createdAt: stamp,
            isPinned: true,
            kind: .text,
            preview: "Hello ClipKeep",
            sourceBundleID: "com.example.notes",
            sourceAppName: "Notes",
            text: "Hello ClipKeep\nsecond line",
            contentHash: "hash-text"
        )
        let files = sampleItem(
            id: UUID(uuidString: "22222222-3333-4444-5555-666666666666")!,
            createdAt: stamp.addingTimeInterval(-60),
            kind: .files,
            preview: "Report.pdf",
            filePaths: ["/Users/example/Report.pdf"],
            fileBookmarks: [Data([0x01, 0x02, 0xFF, 0x10])],
            contentHash: "hash-files"
        )
        let image = sampleItem(
            id: imageID,
            createdAt: stamp.addingTimeInterval(-120),
            kind: .image,
            preview: "pixel",
            imagePNGData: pngRed,
            contentHash: "hash-image"
        )

        let archive: HistoryArchive
        do {
            archive = try HistoryArchive.build(
                items: [text, files, image],
                loadPayload: { _ in nil },
                exportedAt: stamp,
                appVersion: "1.2.0"
            )
        } catch {
            return "build failed: \(error.localizedDescription)"
        }

        if archive.items.count != 3 { return "expected 3 clips" }
        if archive.payloads.count != 1 { return "expected 1 image payload" }
        if archive.payloads["\(imageID.uuidString).png"] != pngRed { return "image bytes were not stored" }
        if archive.items.contains(where: { $0.imagePNGData != nil }) { return "inline image leaked into the archive" }
        if archive.manifest.format != HistoryArchive.formatID { return "manifest format" }
        if archive.manifest.itemCount != 3 || archive.manifest.pinnedCount != 1 { return "manifest counts" }

        let decoded: HistoryArchive
        do {
            decoded = try HistoryArchive.read(data: try archive.encodedData())
        } catch {
            return "read failed: \(error.localizedDescription)"
        }
        if decoded.items.map(\.id) != archive.items.map(\.id) { return "id order changed" }
        if decoded.items.map(\.contentHash) != ["hash-text", "hash-files", "hash-image"] { return "hashes changed" }
        if decoded.items[0].text != "Hello ClipKeep\nsecond line" { return "text changed" }
        if decoded.items[0].isPinned != true { return "pin was dropped" }
        if decoded.items[0].sourceBundleID != "com.example.notes" { return "source app changed" }
        if decoded.items[1].filePaths != ["/Users/example/Report.pdf"] { return "file path changed" }
        if decoded.items[1].fileBookmarks != [Data([0x01, 0x02, 0xFF, 0x10])] { return "file bookmark changed" }
        if decoded.payloads["\(imageID.uuidString).png"] != pngRed { return "image bytes changed" }
        if abs(decoded.manifest.exportedAt.timeIntervalSince(stamp)) > 1 {
            return "export date changed"
        }
        if abs(decoded.items[0].createdAt.timeIntervalSince(stamp)) > 1 {
            return "clip date changed"
        }
        return nil
    }

    private static func deterministicEncoding() -> String? {
        let item = sampleItem(
            id: UUID(uuidString: "33333333-4444-5555-6666-777777777777")!,
            createdAt: stamp,
            kind: .text,
            preview: "same",
            text: "same",
            contentHash: "hash-same"
        )
        do {
            let first = try HistoryArchive.build(
                items: [item],
                loadPayload: { _ in nil },
                exportedAt: stamp,
                appVersion: "1.2.0"
            ).encodedData()
            let second = try HistoryArchive.build(
                items: [item],
                loadPayload: { _ in nil },
                exportedAt: stamp,
                appVersion: "1.2.0"
            ).encodedData()
            if first != second { return "encoding was not stable" }
        } catch {
            return "determinism build failed: \(error.localizedDescription)"
        }
        return nil
    }

    private static func rejectsBadMagic() -> String? {
        do {
            _ = try HistoryArchive.read(data: Data(repeating: 0, count: 16))
            return "bad magic was accepted"
        } catch HistoryArchiveError.unrecognized {
            return nil
        } catch {
            return "bad magic threw \(error.localizedDescription)"
        }
    }

    private static func rejectsFutureVersion() -> String? {
        let data = rawContainer(version: 2, files: [])
        do {
            _ = try HistoryArchive.read(data: data)
            return "version 2 was accepted"
        } catch HistoryArchiveError.unsupportedVersion(let version) where version == 2 {
            return nil
        } catch {
            return "version 2 threw \(error.localizedDescription)"
        }
    }

    private static func exportFormatReadsLegacyAndRejectsUnknown() -> String? {
        let legacyID = UUID(uuidString: "ABCDABCD-ABCD-ABCD-ABCD-ABCDABCDABCD")!
        let manifest = """
        {"appVersion":"1.2.0","exportedAt":"2023-11-14T22:13:20Z","format":"CLIPKEEP/1","itemCount":1,"pinnedCount":1}
        """
        let history = """
        [{"contentHash":"hash-legacy","createdAt":"2023-11-14T22:13:20Z","id":"\(legacyID.uuidString)","isPinned":true,"kind":"text","preview":"Legacy","text":"Legacy clip"}]
        """
        do {
            let data = try HistoryArchive.encodeContainer(files: [
                ("manifest.json", Data(manifest.utf8)),
                ("history.json", Data(history.utf8)),
            ])
            let decoded = try HistoryArchive.read(data: data)
            guard decoded.manifest.format == HistoryArchive.legacyFormatID else {
                return "CLIPKEEP/1 was relabeled"
            }
            guard decoded.items.count == 1, decoded.items[0].text == "Legacy clip", decoded.items[0].isPinned else {
                return "CLIPKEEP/1 object record was not read"
            }
        } catch {
            return "CLIPKEEP/1 object export failed: \(error.localizedDescription)"
        }

        do {
            let data = try HistoryArchive.encodeContainer(files: [
                ("manifest.json", Data(manifest.utf8)),
            ])
            _ = try HistoryArchive.read(data: data)
            return "CLIPKEEP/1 without history was accepted"
        } catch HistoryArchiveError.damaged("missing history") {
        } catch {
            return "CLIPKEEP/1 without history threw \(error.localizedDescription)"
        }

        let current = sampleItem(
            id: legacyID,
            createdAt: stamp,
            isPinned: true,
            kind: .text,
            preview: "Legacy",
            text: "Legacy clip",
            contentHash: "hash-legacy"
        )
        do {
            let archive = try HistoryArchive.build(
                items: [current],
                loadPayload: { _ in nil },
                exportedAt: stamp,
                appVersion: "1.2.12"
            )
            guard archive.manifest.format == HistoryArchive.formatID else { return "new export is not CLIPKEEP/2" }
            var files = try HistoryArchive.decodeContainer(try archive.encodedData())
            guard let manifestIndex = files.firstIndex(where: { $0.path == "manifest.json" }),
                  var object = try JSONSerialization.jsonObject(with: files[manifestIndex].data) as? [String: Any]
            else {
                return "new export is missing a manifest"
            }
            object["format"] = HistoryArchive.legacyFormatID
            let manifestData = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            files[manifestIndex] = ("manifest.json", manifestData)
            let arrayLegacy = try HistoryArchive.read(data: try HistoryArchive.encodeContainer(files: files))
            guard arrayLegacy.manifest.format == HistoryArchive.legacyFormatID else {
                return "CLIPKEEP/1 array export was relabeled"
            }
            guard arrayLegacy.items.count == 1, arrayLegacy.items[0].text == "Legacy clip" else {
                return "CLIPKEEP/1 array export was not read"
            }
        } catch {
            return "CLIPKEEP/1 array export failed: \(error.localizedDescription)"
        }

        let unknown = manifest.replacingOccurrences(of: "CLIPKEEP/1", with: "CLIPKEEP/3")
        let futureRecords = #"{"clips":[{"shape":"future"}]}"#
        do {
            let data = try HistoryArchive.encodeContainer(files: [
                ("manifest.json", Data(unknown.utf8)),
                ("history.json", Data(futureRecords.utf8)),
            ])
            _ = try HistoryArchive.read(data: data)
            return "CLIPKEEP/3 was accepted"
        } catch HistoryArchiveError.unsupportedFormat(let format) where format == "CLIPKEEP/3" {
        } catch {
            return "CLIPKEEP/3 threw \(error.localizedDescription)"
        }

        do {
            let data = try HistoryArchive.encodeContainer(files: [
                ("manifest.json", Data(unknown.utf8)),
            ])
            _ = try HistoryArchive.read(data: data)
            return "CLIPKEEP/3 without history was accepted"
        } catch HistoryArchiveError.unsupportedFormat(let format) where format == "CLIPKEEP/3" {
            return nil
        } catch {
            return "CLIPKEEP/3 without history threw \(error.localizedDescription)"
        }
    }

    private static func rejectsUnsafePath() -> String? {
        let data = rawContainer(files: [("payloads/../../outside.png", pngRed)])
        do {
            _ = try HistoryArchive.read(data: data)
            return "unsafe path was accepted"
        } catch HistoryArchiveError.unsafePath {
            return nil
        } catch {
            return "unsafe path threw \(error.localizedDescription)"
        }
    }

    private static func rejectsTruncation() -> String? {
        let item = sampleItem(
            id: UUID(uuidString: "44444444-5555-6666-7777-888888888888")!,
            createdAt: stamp,
            kind: .text,
            preview: "cut",
            text: "cut",
            contentHash: "hash-cut"
        )
        do {
            var data = try HistoryArchive.build(
                items: [item],
                loadPayload: { _ in nil },
                exportedAt: stamp,
                appVersion: "1.2.0"
            ).encodedData()
            data.removeLast()
            _ = try HistoryArchive.read(data: data)
            return "truncated file was accepted"
        } catch HistoryArchiveError.damaged {
            return nil
        } catch {
            return "truncated file threw \(error.localizedDescription)"
        }
    }

    private static func rejectsMissingPayload() -> String? {
        let id = UUID(uuidString: "55555555-6666-7777-8888-999999999999")!
        let item = sampleItem(
            id: id,
            createdAt: stamp,
            kind: .image,
            preview: "gone",
            imagePayloadName: "\(id.uuidString).png",
            contentHash: "hash-gone"
        )
        do {
            _ = try HistoryArchive.build(items: [item], loadPayload: { _ in nil }, exportedAt: stamp, appVersion: "1.2.0")
            return "missing image was accepted"
        } catch HistoryArchiveError.missingPayload {
            return nil
        } catch {
            return "missing image threw \(error.localizedDescription)"
        }
    }

    private static func rejectsNonPNG() -> String? {
        let item = sampleItem(
            id: UUID(uuidString: "66666666-7777-8888-9999-AAAAAAAAAAAA")!,
            createdAt: stamp,
            kind: .image,
            preview: "nope",
            imagePNGData: Data("not a png".utf8),
            contentHash: "hash-nope"
        )
        do {
            _ = try HistoryArchive.build(items: [item], loadPayload: { _ in nil }, exportedAt: stamp, appVersion: "1.2.0")
            return "non-PNG image was accepted"
        } catch HistoryArchiveError.notPNG {
            return nil
        } catch {
            return "non-PNG threw \(error.localizedDescription)"
        }
    }

    private static func storeRoundTripReplaceMergeAndTrim() -> String? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-selftest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let imageID = UUID(uuidString: "ABCDABCD-1234-5678-9ABC-DEF012345678")!
        let source = HistoryStore(storageDirectory: root.appendingPathComponent("source"), settings: .default)
        source.add(sampleItem(
            id: imageID,
            createdAt: stamp,
            kind: .image,
            preview: "pixel",
            imagePNGData: pngRed,
            contentHash: "hash-red"
        ))
        source.add(sampleItem(
            id: UUID(uuidString: "99999999-8888-7777-6666-555555555555")!,
            createdAt: stamp.addingTimeInterval(10),
            isPinned: true,
            kind: .text,
            preview: "pinned note",
            text: "pinned note",
            contentHash: "hash-pinned"
        ))
        source.add(sampleItem(
            id: UUID(uuidString: "12121212-3434-5656-7878-909090909090")!,
            createdAt: stamp.addingTimeInterval(20),
            kind: .files,
            preview: "Notes.txt",
            filePaths: ["/tmp/Notes.txt"],
            fileBookmarks: [Data([0x0A, 0x0B])],
            contentHash: "hash-notes"
        ))

        let file = root.appendingPathComponent("history.clipkeep")
        let exported: HistoryArchive
        do {
            exported = try source.exportHistory(to: file, exportedAt: stamp)
        } catch {
            return "store export failed: \(error.localizedDescription)"
        }

        let restored = HistoryStore(storageDirectory: root.appendingPathComponent("restored"), settings: .default)
        let replaceResult: HistoryImportResult
        do {
            let archive = try HistoryArchive.read(from: file)
            replaceResult = try restored.importHistory(archive, mode: .replace)
        } catch {
            return "store replace failed: \(error.localizedDescription)"
        }
        if replaceResult.resultingCount != 3 || restored.items.count != 3 {
            return "replace count \(restored.items.count)"
        }
        if restored.items.map(\.contentHash).sorted() != ["hash-notes", "hash-pinned", "hash-red"] {
            return "replace hashes \(restored.items.map(\.contentHash))"
        }
        guard let pinned = restored.items.first(where: { $0.contentHash == "hash-pinned" }) else {
            return "pinned clip missing after replace"
        }
        if pinned.text != "pinned note" || pinned.isPinned != true { return "pinned clip changed" }
        guard let files = restored.items.first(where: { $0.contentHash == "hash-notes" }) else {
            return "file clip missing after replace"
        }
        if files.filePaths != ["/tmp/Notes.txt"] || files.fileBookmarks != [Data([0x0A, 0x0B])] {
            return "file clip changed"
        }
        guard let image = restored.items.first(where: { $0.id == imageID }) else {
            return "image id changed"
        }
        let imageURL = restored.payloadsDir.appendingPathComponent("\(imageID.uuidString).png")
        if (try? Data(contentsOf: imageURL)) != pngRed { return "restored image bytes differ" }
        if image.imagePNGData != nil { return "restored image kept inline bytes" }

        restored.add(sampleItem(
            id: UUID(),
            createdAt: stamp.addingTimeInterval(30),
            kind: .text,
            preview: "local only",
            text: "local only",
            contentHash: "hash-local"
        ))
        let merge: HistoryImportResult
        do {
            merge = try restored.importHistory(exported, mode: .merge)
        } catch {
            return "merge failed: \(error.localizedDescription)"
        }
        if merge.skippedDuplicates != 3 { return "merge skipped \(merge.skippedDuplicates)" }
        if merge.added != 0 { return "merge added \(merge.added)" }
        if restored.items.contains(where: { $0.contentHash == "hash-local" }) == false {
            return "merge dropped the local clip"
        }

        let clobber = HistoryStore(storageDirectory: root.appendingPathComponent("clobber"), settings: .default)
        clobber.add(sampleItem(
            id: imageID,
            createdAt: stamp,
            kind: .image,
            preview: "red",
            imagePNGData: pngRed,
            contentHash: "hash-red"
        ))
        let incoming = sampleItem(
            id: imageID,
            createdAt: stamp.addingTimeInterval(5),
            kind: .image,
            preview: "black",
            imagePNGData: pngBlack,
            contentHash: "hash-black"
        )
        let incomingArchive: HistoryArchive
        do {
            incomingArchive = try HistoryArchive.build(
                items: [incoming],
                loadPayload: { _ in nil },
                exportedAt: stamp,
                appVersion: "1.2.0"
            )
            _ = try clobber.importHistory(incomingArchive, mode: .merge)
        } catch {
            return "clobber merge failed: \(error.localizedDescription)"
        }
        let originalURL = clobber.payloadsDir.appendingPathComponent("\(imageID.uuidString).png")
        if (try? Data(contentsOf: originalURL)) != pngRed {
            return "merge overwrote an existing image"
        }
        guard let added = clobber.items.first(where: { $0.contentHash == "hash-black" }) else {
            return "merged image clip missing"
        }
        if added.id == imageID { return "merged clip reused an existing id" }
        guard let addedName = added.imagePayloadName else { return "merged image has no payload" }
        if addedName == "\(imageID.uuidString).png" { return "merged image reused the existing payload name" }
        if (try? Data(contentsOf: clobber.payloadsDir.appendingPathComponent(addedName))) != pngBlack {
            return "merged image bytes missing"
        }

        let wiped = HistoryStore(storageDirectory: root.appendingPathComponent("wiped"), settings: .default)
        wiped.add(sampleItem(
            id: imageID,
            createdAt: stamp,
            kind: .image,
            preview: "red",
            imagePNGData: pngRed,
            contentHash: "hash-red"
        ))
        let textOnly = sampleItem(
            id: UUID(uuidString: "ABABABAB-CDCD-EFEF-1212-343434343434")!,
            createdAt: stamp,
            kind: .text,
            preview: "only text",
            text: "only text",
            contentHash: "hash-only"
        )
        do {
            let archive = try HistoryArchive.build(
                items: [textOnly],
                loadPayload: { _ in nil },
                exportedAt: stamp,
                appVersion: "1.2.0"
            )
            _ = try wiped.importHistory(archive, mode: .replace)
        } catch {
            return "text replace failed: \(error.localizedDescription)"
        }
        if wiped.items.map(\.contentHash) != ["hash-only"] { return "replace did not match the file" }
        if FileManager.default.fileExists(atPath: wiped.payloadsDir.appendingPathComponent("\(imageID.uuidString).png").path) {
            return "replace left the old image on disk"
        }

        var limited = AppSettings.default
        limited.maxHistoryCount = 10
        let trimmedStore = HistoryStore(
            storageDirectory: root.appendingPathComponent("trimmed"),
            settings: limited
        )
        var many: [ClipboardItem] = []
        for index in 0..<12 {
            many.append(sampleItem(
                id: UUID(),
                createdAt: stamp.addingTimeInterval(TimeInterval(index)),
                kind: .text,
                preview: "u\(index)",
                text: "u\(index)",
                contentHash: "hash-u\(index)"
            ))
        }
        many.append(sampleItem(
            id: UUID(uuidString: "FEDCBA98-7654-3210-FEDC-BA9876543210")!,
            createdAt: stamp.addingTimeInterval(-10_000),
            isPinned: true,
            kind: .text,
            preview: "keep pinned",
            text: "keep pinned",
            contentHash: "hash-keep"
        ))
        let trimResult: HistoryImportResult
        do {
            let archive = try HistoryArchive.build(
                items: many,
                loadPayload: { _ in nil },
                exportedAt: stamp,
                appVersion: "1.2.0"
            )
            trimResult = try trimmedStore.importHistory(archive, mode: .replace)
        } catch {
            return "trim import failed: \(error.localizedDescription)"
        }
        if trimResult.trimmed != 2 { return "trimmed \(trimResult.trimmed)" }
        if trimmedStore.items.count != 11 { return "trim left \(trimmedStore.items.count)" }
        if trimmedStore.items.contains(where: { $0.contentHash == "hash-keep" && $0.isPinned }) == false {
            return "trim dropped the pinned clip"
        }
        if trimmedStore.items.contains(where: { $0.contentHash == "hash-u0" }) {
            return "trim kept the oldest unpinned clip"
        }
        if trimmedStore.items.contains(where: { $0.contentHash == "hash-u11" }) == false {
            return "trim dropped a newest unpinned clip"
        }
        return nil
    }

    private static func sharedPayloadSurvivesRemoval() -> String? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-shared-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sharedID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let otherID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let pinnedID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let name = "\(sharedID.uuidString).png"
        let pinned = sampleItem(
            id: pinnedID,
            createdAt: stamp,
            isPinned: true,
            kind: .image,
            preview: "pinned",
            imagePayloadName: name,
            contentHash: "hash-shared-pinned"
        )
        let loose = sampleItem(
            id: otherID,
            createdAt: stamp.addingTimeInterval(10),
            kind: .image,
            preview: "loose",
            imagePayloadName: name,
            contentHash: "hash-shared-loose"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Payloads", isDirectory: true),
                withIntermediateDirectories: true
            )
            try pngRed.write(to: root.appendingPathComponent("Payloads").appendingPathComponent(name))
            try encoder.encode([pinned, loose]).write(to: root.appendingPathComponent("history.json"))
        } catch {
            return "could not plant a shared image: \(error.localizedDescription)"
        }

        let store = HistoryStore(storageDirectory: root, settings: .default)
        guard store.items.count == 2 else { return "shared image changed the clip count" }
        let payload = store.payloadsDir.appendingPathComponent(name)
        store.clearUnpinned()
        guard store.items.count == 1, store.items[0].id == pinnedID else {
            return "clear unpinned removed the pinned clip"
        }
        guard (try? Data(contentsOf: payload)) == pngRed else { return "clear unpinned deleted the pinned image" }

        let again = sampleItem(
            id: otherID,
            createdAt: stamp.addingTimeInterval(20),
            kind: .image,
            preview: "loose again",
            imagePayloadName: name,
            contentHash: "hash-shared-again"
        )
        store.add(again)
        guard store.items.count == 2 else { return "shared image was not added again" }
        store.remove(otherID)
        guard store.items.count == 1, store.items[0].id == pinnedID else { return "remove dropped the other shared clip" }
        guard (try? Data(contentsOf: payload)) == pngRed else { return "remove deleted the image still in use" }
        guard store.imageData(for: store.items[0]) == pngRed else { return "remaining clip lost its image" }

        var tight = AppSettings.default
        tight.maxPayloadStorageMB = 1
        let heavy = paddedPNG(1_200 * 1024)
        let heavyName = "\(sharedID.uuidString).png"
        let smallName = "\(UUID(uuidString: "55555555-5555-5555-5555-555555555555")!.uuidString).png"
        let textID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        let smallID = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!

        func plant(_ directory: URL, items: [ClipboardItem], files: [(String, Data)]) -> String? {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let payloads = directory.appendingPathComponent("Payloads", isDirectory: true)
                try FileManager.default.createDirectory(at: payloads, withIntermediateDirectories: true)
                for (name, data) in files {
                    try data.write(to: payloads.appendingPathComponent(name))
                }
                try encoder.encode(items).write(to: directory.appendingPathComponent("history.json"))
            } catch {
                return error.localizedDescription
            }
            return nil
        }

        let first = sampleItem(
            id: sharedID,
            createdAt: stamp,
            kind: .image,
            preview: "one",
            imagePayloadName: heavyName,
            contentHash: "hash-heavy-one"
        )
        let second = sampleItem(
            id: otherID,
            createdAt: stamp.addingTimeInterval(5),
            kind: .image,
            preview: "two",
            imagePayloadName: heavyName,
            contentHash: "hash-heavy-two"
        )
        let note = sampleItem(
            id: textID,
            createdAt: stamp.addingTimeInterval(30),
            kind: .text,
            preview: "note",
            text: "note",
            contentHash: "hash-note"
        )
        let budgetRoot = root.appendingPathComponent("budget", isDirectory: true)
        if let error = plant(budgetRoot, items: [note, first, second], files: [(heavyName, heavy)]) {
            return "could not plant a shared image over the budget: \(error)"
        }
        let budgetStore = HistoryStore(storageDirectory: budgetRoot, settings: tight)
        guard budgetStore.items.map(\.id) == [textID] else {
            return "budget kept unpinned clips that share an image (\(budgetStore.items.map(\.preview)))"
        }
        guard FileManager.default.fileExists(
            atPath: budgetStore.payloadsDir.appendingPathComponent(heavyName).path
        ) == false else { return "budget kept a shared image nobody pinned" }

        let pinnedClip = sampleItem(
            id: pinnedID,
            createdAt: stamp,
            isPinned: true,
            kind: .image,
            preview: "pinned",
            imagePayloadName: heavyName,
            contentHash: "hash-heavy-pinned"
        )
        let pinnedRoot = root.appendingPathComponent("pinned-budget", isDirectory: true)
        if let error = plant(pinnedRoot, items: [pinnedClip, second], files: [(heavyName, heavy)]) {
            return "could not plant a pinned shared image: \(error)"
        }
        let pinnedStore = HistoryStore(storageDirectory: pinnedRoot, settings: tight)
        guard Set(pinnedStore.items.map(\.id)) == [pinnedID, otherID] else {
            return "budget removed a shared image a pinned clip still uses"
        }
        guard FileManager.default.fileExists(
            atPath: pinnedStore.payloadsDir.appendingPathComponent(heavyName).path
        ) else { return "budget deleted an image a pinned clip still uses" }
        guard pinnedStore.isPayloadBudgetExceeded else {
            return "pinned shared image was not reported over budget"
        }

        let recentShared = sampleItem(
            id: otherID,
            createdAt: stamp.addingTimeInterval(40 * 24 * 60 * 60),
            kind: .image,
            preview: "today",
            imagePayloadName: heavyName,
            contentHash: "hash-shared-today"
        )
        let yesterday = sampleItem(
            id: smallID,
            createdAt: stamp.addingTimeInterval(39 * 24 * 60 * 60),
            kind: .image,
            preview: "yesterday",
            imagePayloadName: smallName,
            contentHash: "hash-yesterday"
        )
        let aged = paddedPNG(600 * 1024)
        let mixedRoot = root.appendingPathComponent("mixed-budget", isDirectory: true)
        if let error = plant(
            mixedRoot,
            items: [first, recentShared, yesterday],
            files: [(heavyName, aged), (smallName, aged)]
        ) {
            return "could not plant a recently copied shared image: \(error)"
        }
        let mixedStore = HistoryStore(storageDirectory: mixedRoot, settings: tight)
        guard Set(mixedStore.items.map(\.id)) == [sharedID, otherID] else {
            return "budget evicted a shared image copied more recently (\(mixedStore.items.map(\.preview)))"
        }
        guard FileManager.default.fileExists(
            atPath: mixedStore.payloadsDir.appendingPathComponent(heavyName).path
        ) else { return "budget deleted the recently copied shared image" }
        guard FileManager.default.fileExists(
            atPath: mixedStore.payloadsDir.appendingPathComponent(smallName).path
        ) == false else { return "budget kept the image last copied yesterday" }
        return nil
    }

    private static func repeatedCopyKeepsImageWhenSaveFails() -> String? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-inline-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(storageDirectory: root, settings: .default)
        do {
            try FileManager.default.removeItem(at: store.payloadsDir)
            try Data("not a directory".utf8).write(to: store.payloadsDir)
        } catch {
            return "could not block payload saves: \(error.localizedDescription)"
        }
        let first = sampleItem(
            id: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!,
            createdAt: stamp,
            kind: .image,
            preview: "pixel",
            imagePNGData: pngRed,
            contentHash: "hash-inline-repeat"
        )
        let second = sampleItem(
            id: UUID(uuidString: "55555555-5555-5555-5555-555555555555")!,
            createdAt: stamp.addingTimeInterval(5),
            kind: .image,
            preview: "pixel",
            imagePNGData: pngRed,
            contentHash: "hash-inline-repeat"
        )
        store.add(first)
        guard store.items.count == 1 else { return "first image was not kept" }
        guard store.imageData(for: store.items[0]) == pngRed else { return "failed save dropped the image" }
        store.add(second)
        guard store.items.count == 1 else { return "repeat created a second clip" }
        guard store.imageData(for: store.items[0]) == pngRed else { return "repeat dropped the image" }
        guard store.items[0].id == first.id else { return "repeat replaced the original clip" }
        return nil
    }

    /// A failed history.json write must keep the clip and its image. A later successful save still trims.
    private static func failedHistorySaveKeepsPayload() -> String? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-save-fail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let imageID = UUID(uuidString: "12121212-1212-1212-1212-121212121212")!
        let name = "\(imageID.uuidString).png"
        let png = paddedPNG(1_200 * 1024)
        let item = sampleItem(
            id: imageID,
            createdAt: stamp,
            kind: .image,
            preview: "kept",
            imagePayloadName: name,
            contentHash: "hash-save-fail"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let historyURL = root.appendingPathComponent("history.json")
        let payloadURL = root.appendingPathComponent("Payloads", isDirectory: true).appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(
                at: payloadURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try png.write(to: payloadURL)
            try encoder.encode([item]).write(to: historyURL)
        } catch {
            return "could not plant history for a failed save: \(error.localizedDescription)"
        }

        let store = HistoryStore(storageDirectory: root, settings: .default)
        guard store.items.count == 1, store.items[0].id == imageID else {
            return "failed-save fixture dropped the clip"
        }
        guard (try? Data(contentsOf: payloadURL)) == png else {
            return "failed-save fixture dropped the image"
        }

        func blockHistory() -> String? {
            do {
                try FileManager.default.removeItem(at: historyURL)
                try FileManager.default.createDirectory(at: historyURL, withIntermediateDirectories: true)
            } catch {
                return error.localizedDescription
            }
            return nil
        }
        func allowHistory() -> String? {
            do {
                try FileManager.default.removeItem(at: historyURL)
            } catch {
                return error.localizedDescription
            }
            return nil
        }
        func stillKept(_ label: String) -> String? {
            guard store.items.count == 1, store.items[0].id == imageID else {
                return "\(label) dropped the clip"
            }
            guard (try? Data(contentsOf: payloadURL)) == png else {
                return "\(label) deleted the image"
            }
            return nil
        }

        if let error = blockHistory() { return "could not block history saves: \(error)" }
        store.clearAll()
        if let error = stillKept("failed clear") { return error }
        store.clearUnpinned()
        if let error = stillKept("failed clear unpinned") { return error }
        store.remove(imageID)
        if let error = stillKept("failed remove") { return error }

        if let error = allowHistory() { return "could not allow history saves: \(error)" }
        store.togglePin(imageID)
        guard store.items.count == 1, store.items[0].isPinned else {
            return "pin after a failed save dropped the clip"
        }
        guard (try? Data(contentsOf: payloadURL)) == png else {
            return "pin after a failed save deleted the image"
        }
        store.togglePin(imageID)
        if let error = stillKept("unpin after a failed save") { return error }

        if let error = blockHistory() { return "could not block history saves again: \(error)" }
        var tight = AppSettings.default
        tight.maxPayloadStorageMB = 1
        store.settings = tight
        if let error = stillKept("failed budget trim") { return error }

        if let error = allowHistory() { return "could not allow history saves again: \(error)" }
        var roomy = AppSettings.default
        roomy.maxPayloadStorageMB = 200
        store.settings = roomy
        if let error = stillKept("save after a failed trim") { return error }
        store.settings = tight
        guard store.items.isEmpty else { return "budget trim kept the clip after history could be saved" }
        guard FileManager.default.fileExists(atPath: payloadURL.path) == false else {
            return "budget trim left the image after history could be saved"
        }
        return nil
    }

    /// A budget trim that cannot rewrite history.json during launch keeps the clip in the panel.
    private static func failedLaunchTrimKeepsClip() -> String? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-launch-trim-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        let imageID = UUID(uuidString: "13131313-1313-1313-1313-131313131313")!
        let name = "\(imageID.uuidString).png"
        let png = paddedPNG(1_200 * 1024)
        let item = sampleItem(
            id: imageID,
            createdAt: stamp,
            kind: .image,
            preview: "launch",
            imagePayloadName: name,
            contentHash: "hash-launch-trim"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let payloadURL = root.appendingPathComponent("Payloads", isDirectory: true).appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(
                at: payloadURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try png.write(to: payloadURL)
            try encoder.encode([item]).write(to: root.appendingPathComponent("history.json"))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        } catch {
            return "could not plant a read-only history: \(error.localizedDescription)"
        }

        var tight = AppSettings.default
        tight.maxPayloadStorageMB = 1
        let store = HistoryStore(storageDirectory: root, settings: tight)
        guard store.items.contains(where: { $0.id == imageID }) else {
            return "failed launch trim dropped the clip"
        }
        guard (try? Data(contentsOf: payloadURL)) == png else {
            return "failed launch trim deleted the image"
        }

        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        } catch {
            return "could not restore history writes: \(error.localizedDescription)"
        }
        store.add(sampleItem(
            id: UUID(uuidString: "14141414-1414-1414-1414-141414141414")!,
            createdAt: stamp.addingTimeInterval(5),
            kind: .text,
            preview: "note",
            text: "note",
            contentHash: "hash-launch-note"
        ))
        guard store.items.contains(where: { $0.id == imageID }) == false else {
            return "launch trim kept the clip after history could be saved"
        }
        guard FileManager.default.fileExists(atPath: payloadURL.path) == false else {
            return "launch trim left the image after history could be saved"
        }
        return nil
    }

    private static func unsafePayloadNameStaysInsidePayloads() -> String? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-escape-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let secret = root.appendingPathComponent("secret.png")
        let item = sampleItem(
            id: UUID(uuidString: "66666666-6666-6666-6666-666666666666")!,
            createdAt: stamp,
            kind: .image,
            preview: "escape",
            imagePayloadName: "../secret.png",
            contentHash: "hash-escape"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("keep-me".utf8).write(to: secret)
            try encoder.encode([item]).write(to: root.appendingPathComponent("history.json"))
        } catch {
            return "could not plant an unsafe payload name: \(error.localizedDescription)"
        }
        let store = HistoryStore(storageDirectory: root, settings: .default)
        guard (try? Data(contentsOf: secret)) == Data("keep-me".utf8) else {
            return "opening history changed a file outside Payloads"
        }
        guard store.items.count == 1 else { return "unsafe payload name dropped the clip" }
        guard store.items[0].imagePayloadName == nil else { return "unsafe payload name was kept" }
        guard store.imageData(for: store.items[0]) == nil else { return "unsafe payload name was read" }
        store.remove(item.id)
        guard (try? Data(contentsOf: secret)) == Data("keep-me".utf8) else {
            return "remove deleted a file outside Payloads"
        }
        return nil
    }

    private static func symlinkPayloadIsNotFollowed() -> String? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-symlink-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let secret = root.appendingPathComponent("secret.bin")
        let secretBytes = Data("outside-secret".utf8)
        let itemID = UUID(uuidString: "88888888-8888-8888-8888-888888888888")!
        let payloadName = "\(itemID.uuidString).png"
        let item = sampleItem(
            id: itemID,
            createdAt: stamp,
            kind: .image,
            preview: "symlink",
            imagePayloadName: payloadName,
            contentHash: "hash-symlink"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let payloads = root.appendingPathComponent("Payloads", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: payloads, withIntermediateDirectories: true)
            try secretBytes.write(to: secret)
            try FileManager.default.createSymbolicLink(
                at: payloads.appendingPathComponent(payloadName),
                withDestinationURL: secret
            )
            try encoder.encode([item]).write(to: root.appendingPathComponent("history.json"))
        } catch {
            return "could not plant a symlink payload: \(error.localizedDescription)"
        }

        let store = HistoryStore(storageDirectory: root, settings: .default)
        guard store.items.count == 1 else { return "symlink payload dropped the clip" }
        guard store.imageData(for: store.items[0]) == nil else { return "symlink payload was read" }
        guard (try? Data(contentsOf: secret)) == secretBytes else {
            return "opening history changed a file outside Payloads"
        }
        if let archive = try? store.makeHistoryArchive(exportedAt: stamp),
           archive.payloads.values.contains(secretBytes) {
            return "export packed a file outside Payloads"
        }

        let writeID = UUID(uuidString: "99999999-9999-9999-9999-999999999999")!
        let writeName = "\(writeID.uuidString).png"
        do {
            try FileManager.default.createSymbolicLink(
                at: store.payloadsDir.appendingPathComponent(writeName),
                withDestinationURL: secret
            )
        } catch {
            return "could not plant a symlink for a new image: \(error.localizedDescription)"
        }
        store.add(sampleItem(
            id: writeID,
            createdAt: stamp.addingTimeInterval(5),
            kind: .image,
            preview: "pixel",
            imagePNGData: pngRed,
            contentHash: "hash-symlink-write"
        ))
        guard (try? Data(contentsOf: secret)) == secretBytes else {
            return "saving an image wrote through a symlink payload"
        }
        guard let saved = store.items.first(where: { $0.id == writeID }) else {
            return "saving an image dropped the clip"
        }
        guard store.imageData(for: saved) == pngRed else { return "saving an image dropped the picture" }
        guard saved.imagePayloadName != writeName else { return "saving an image used a symlink payload name" }

        store.remove(itemID)
        guard (try? Data(contentsOf: secret)) == secretBytes else {
            return "remove changed a file outside Payloads"
        }
        return nil
    }

    private static func containerFitsFullImageHistory() -> String? {
        let clipCap = HistoryArchiveLimits.maxEntries
        let containerCap = HistoryArchiveLimits.maxContainerEntries
        guard containerCap == clipCap + 2 else {
            return "container cap must leave room for manifest.json and history.json"
        }
        var files: [(String, Data)] = []
        files.reserveCapacity(containerCap)
        let empty = Data()
        for index in 0..<containerCap {
            files.append(("e\(index)", empty))
        }
        do {
            let data = try HistoryArchive.encodeContainer(files: files)
            let decoded = try HistoryArchive.decodeContainer(data)
            guard decoded.count == containerCap else { return "container dropped an entry at the full-history cap" }
        } catch {
            return "full history container was refused: \(error.localizedDescription)"
        }
        files.append(("overflow", empty))
        do {
            _ = try HistoryArchive.encodeContainer(files: files)
            return "container accepted more files than a full history"
        } catch {
            return nil
        }
    }

    private static func historyFileIsCompact() -> String? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-compact-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let item = sampleItem(
            id: UUID(uuidString: "77777777-8888-9999-AAAA-BBBBBBBBBBBB")!,
            createdAt: stamp,
            isPinned: true,
            kind: .text,
            preview: "line",
            text: "one\ntwo",
            contentHash: "hash-compact"
        )
        let pretty = JSONEncoder()
        pretty.outputFormatting = [.prettyPrinted, .sortedKeys]
        pretty.dateEncodingStrategy = .iso8601
        let historyURL = root.appendingPathComponent("history.json")
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try pretty.encode([item]).write(to: historyURL)
        } catch {
            return "could not plant a pretty history: \(error.localizedDescription)"
        }

        let store = HistoryStore(storageDirectory: root, settings: .default)
        guard store.items.count == 1, store.items[0].text == "one\ntwo", store.items[0].isPinned else {
            return "compact rewrite changed the clip"
        }
        guard let saved = try? Data(contentsOf: historyURL) else { return "compact history was not written" }
        if saved.contains(0x0A) || saved.contains(0x0D) {
            return "history.json is still pretty-printed"
        }

        let again = HistoryStore(storageDirectory: root, settings: .default)
        guard again.items.count == 1, again.items[0].id == item.id else { return "second load changed the clip" }
        guard (try? Data(contentsOf: historyURL)) == saved else { return "second load rewrote compact history" }

        let freshRoot = root.appendingPathComponent("fresh", isDirectory: true)
        let fresh = HistoryStore(storageDirectory: freshRoot, settings: .default)
        fresh.add(item)
        guard let written = try? Data(contentsOf: freshRoot.appendingPathComponent("history.json")) else {
            return "new history.json was not written"
        }
        if written.contains(0x0A) || written.contains(0x0D) {
            return "new history.json was pretty-printed"
        }
        return nil
    }

    private static func historyOmitsUnusedFields() -> String? {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-array-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(uuidString: "77777777-8888-9999-AAAA-BBBBBBBBBBBB")!
        let old = """
        [{"contentHash":"hash-old","createdAt":"2023-11-14T22:13:20Z","fileBookmarks":[],"filePaths":["/Users/example/Report.pdf"],"id":"\(id.uuidString)","imagePNGData":null,"isPinned":false,"kind":"files","preview":"Report.pdf","sourceBundleID":null,"text":""}]
        """
        let historyURL = root.appendingPathComponent("history.json")
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(old.utf8).write(to: historyURL)
        } catch {
            return "could not plant an object history: \(error.localizedDescription)"
        }

        let store = HistoryStore(storageDirectory: root, settings: .default)
        guard store.items.count == 1 else { return "object history was not read" }
        guard store.items[0].filePaths == ["/Users/example/Report.pdf"] else { return "object history dropped the file path" }
        guard store.items[0].isPinned == false, store.items[0].text == nil, store.items[0].sourceBundleID == nil else {
            return "object history kept an unused field"
        }
        guard let saved = try? Data(contentsOf: historyURL) else { return "array history was not written" }
        guard let rows = jsonRows(saved) else { return "rewritten history.json was not an array of arrays" }
        guard let row = rows.first else { return "rewritten history lost the clip" }
        if row.contains(where: { $0 is NSNull }) { return "history.json still contains null" }
        guard row.contains(where: { ($0 as? String) == "isPinned" }) == false else {
            return "history.json still stores a false pin"
        }
        guard row.contains(where: { ($0 as? String) == "fileBookmarks" }) == false else {
            return "history.json still stores an empty bookmark list"
        }
        guard let paths = field("filePaths", in: row) as? [String], paths == ["/Users/example/Report.pdf"] else {
            return "file paths were not stored as an array"
        }

        let again = HistoryStore(storageDirectory: root, settings: .default)
        guard again.items.count == 1, again.items[0].id == id else { return "second load changed the clip" }
        guard (try? Data(contentsOf: historyURL)) == saved else { return "second load rewrote array history" }

        let freshRoot = root.appendingPathComponent("fresh", isDirectory: true)
        let fresh = HistoryStore(storageDirectory: freshRoot, settings: .default)
        fresh.add(sampleItem(
            id: id,
            createdAt: stamp,
            kind: .text,
            preview: "one",
            text: "one\ntwo",
            contentHash: "hash-array"
        ))
        guard let written = try? Data(contentsOf: freshRoot.appendingPathComponent("history.json")),
              let freshRows = jsonRows(written),
              let freshRow = freshRows.first
        else { return "new history.json was not an array of arrays" }
        guard freshRow.contains(where: { $0 is NSNull }) == false else { return "new history.json contains null" }
        guard field("text", in: freshRow) as? String == "one\ntwo" else { return "new history dropped the text" }
        guard field("filePaths", in: freshRow) == nil else {
            return "new text clip stored an empty path list"
        }
        guard field("isPinned", in: freshRow) == nil else { return "new text clip stored a false pin" }
        return nil
    }

    private static func jsonRows(_ data: Data) -> [[Any]]? {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        return rows.compactMap { $0 as? [Any] }
    }

    /// Optional fields begin after id, date, kind, preview, and content hash.
    private static func field(_ key: String, in row: [Any]) -> Any? {
        var index = 5
        while index < row.count {
            guard let name = row[index] as? String else { return nil }
            if name == key {
                return index + 1 < row.count ? row[index + 1] : nil
            }
            index += 2
        }
        return nil
    }

    private static func copyLeavesClipboardWhenClipIsEmpty() -> String? {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipKeepSelfTest.\(UUID().uuidString)"))
        pasteboard.clearContents()
        guard pasteboard.setString("sentinel", forType: .string) else { return "could not prepare a pasteboard" }
        let monitor = ClipboardMonitor()
        let missing = sampleItem(
            id: UUID(),
            createdAt: stamp,
            kind: .files,
            preview: "gone.txt",
            filePaths: ["/tmp/clipkeep-no-such-file-\(UUID().uuidString)"],
            contentHash: "hash-missing-file"
        )
        if monitor.write(missing, to: pasteboard) {
            return "missing file was written to the pasteboard"
        }
        guard pasteboard.string(forType: .string) == "sentinel" else {
            return "copying a missing file cleared the clipboard"
        }
        guard monitor.copyToPasteboard(missing) == false else {
            return "missing file reported a successful copy"
        }
        guard monitor.copyUnavailableMessage == ClipboardMonitor.copyUnavailableNotice else {
            return "missing file did not say the clip is unavailable"
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkeep-copy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let picture = root.appendingPathComponent("A.png")
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try pngRed.write(to: picture)
        } catch {
            return "could not write an image to copy: \(error.localizedDescription)"
        }
        let image = sampleItem(
            id: UUID(),
            createdAt: stamp,
            kind: .image,
            preview: "A.png",
            imagePNGData: pngRed,
            filePaths: [picture.path],
            contentHash: "hash-copy-image"
        )
        guard monitor.write(image, to: pasteboard) else { return "image clip was not copied" }
        guard pasteboard.data(forType: .png) == pngRed else { return "copied image lost its PNG" }
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard urls.first?.path == picture.path else { return "copied image lost its file" }
        return nil
    }

    private static func paddedPNG(_ bytes: Int) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        if bytes > data.count {
            data.append(Data(repeating: 0, count: bytes - data.count))
        }
        return data
    }

    private static func sampleItem(
        id: UUID,
        createdAt: Date,
        isPinned: Bool = false,
        kind: ClipboardContentKind,
        preview: String,
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        text: String? = nil,
        imagePayloadName: String? = nil,
        imagePNGData: Data? = nil,
        filePaths: [String] = [],
        fileBookmarks: [Data] = [],
        contentHash: String
    ) -> ClipboardItem {
        ClipboardItem(
            id: id,
            createdAt: createdAt,
            isPinned: isPinned,
            kind: kind,
            preview: preview,
            sourceBundleID: sourceBundleID,
            sourceAppName: sourceAppName,
            text: text,
            imagePayloadName: imagePayloadName,
            imagePNGData: imagePNGData,
            filePaths: filePaths,
            fileBookmarks: fileBookmarks,
            contentHash: contentHash
        )
    }

    private static func payloadNames(in directory: URL) -> [String] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return [] }
        return urls.map(\.lastPathComponent).sorted()
    }

    private static func rawContainer(version: UInt16 = 1, files: [(String, Data)]) -> Data {
        var data = Data("CKH1".utf8)
        func appendUInt16(_ value: UInt16) {
            data.append(UInt8(value & 0xff))
            data.append(UInt8(value >> 8))
        }
        func appendUInt32(_ value: UInt32) {
            var rest = value
            for _ in 0..<4 {
                data.append(UInt8(rest & 0xff))
                rest >>= 8
            }
        }
        func appendUInt64(_ value: UInt64) {
            var rest = value
            for _ in 0..<8 {
                data.append(UInt8(rest & 0xff))
                rest >>= 8
            }
        }
        appendUInt16(version)
        appendUInt16(0)
        appendUInt32(UInt32(files.count))
        for file in files {
            let path = Data(file.0.utf8)
            appendUInt16(UInt16(path.count))
            data.append(path)
            appendUInt64(UInt64(file.1.count))
            data.append(file.1)
        }
        return data
    }

    /// 1×1 red PNG.
    private static let pngRed = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
    )!
    /// 1×1 black PNG.
    private static let pngBlack = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!
}
