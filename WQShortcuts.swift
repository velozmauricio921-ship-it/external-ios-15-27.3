//
//  WQShortcuts.swift
//  BAIJ STORE
//
//  The Shortcuts actions. App Intents exist in Swift only, so this is the one
//  Swift file of the app: it declares the actions and their parameters and
//  hands the work to WQShortcuts.h (Objective-C), which runs the same code as
//  the app's own file actions and applies the same rules.
//
//  build.sh compiles it with swiftc and writes Metadata.appintents into the
//  app; without that folder the Shortcuts app lists no actions.
//
//  GPL-3.0-or-later.
//

import AppIntents
import Foundation

// App Intents exist from iOS 16; on iOS 15 BAIJ STORE runs without the
// Shortcuts actions (build.sh weak-links AppIntents for that).

// What an action shows when it fails: the same text the app would show.
@available(iOS 16.0, *)
struct WQShortcutFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

// File work blocks (it waits for the app's I/O queue): keep it off Swift's
// cooperative threads.
@available(iOS 16.0, *)
private func wqRun(_ work: @escaping () -> WQShortcutResult) async throws -> WQShortcutResult {
    let result: WQShortcutResult = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
    guard result.ok else { throw WQShortcutFailure(message: result.message ?? "Failed") }
    return result
}

@available(iOS 16.0, *)
struct WQListFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "List Folder"
    static let description = IntentDescription("Gives the paths of everything in a folder, in any app's container. Needs Allow Shortcuts to Read Files in BAIJ STORE' settings.",
                                               categoryName: "Files")
    static let openAppWhenRun = false

    @Parameter(title: "Folder", description: "The full path of the folder.")
    var folder: String

    static var parameterSummary: some ParameterSummary { Summary("List \(\.$folder)") }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let folder = self.folder
        let result = try await wqRun { wq_shortcut_list(folder) }
        return .result(value: result.paths ?? [])
    }
}

@available(iOS 16.0, *)
struct WQGetFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Get File"
    static let description = IntentDescription("Gives a file from any app's container to the next action. Needs Allow Shortcuts to Read Files in BAIJ STORE' settings.",
                                               categoryName: "Files")
    static let openAppWhenRun = false

    @Parameter(title: "File", description: "The full path of the file.")
    var path: String

    static var parameterSummary: some ParameterSummary { Summary("Get \(\.$path)") }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let path = self.path
        let result = try await wqRun { wq_shortcut_export(path) }
        let url = URL(fileURLWithPath: result.path ?? "")
        return .result(value: IntentFile(fileURL: url, filename: url.lastPathComponent))
    }
}

@available(iOS 16.0, *)
struct WQSaveFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Save File"
    static let description = IntentDescription(
        "Saves a file into a folder of any app's container. Without Replace, a file of the same name is kept and the new one gets a number. Needs Allow Shortcuts to Change Files in BAIJ STORE' settings.",
        categoryName: "Files")
    static let openAppWhenRun = false

    @Parameter(title: "File")
    var file: IntentFile

    @Parameter(title: "Folder", description: "The full path of the folder to save into.")
    var folder: String

    @Parameter(title: "Name", description: "Leave empty to keep the file's name.")
    var name: String?

    @Parameter(title: "Replace Existing", description: "The file from before is kept in BAIJ STORE' Backups.", default: false)
    var replace: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Save \(\.$file) in \(\.$folder)") {
            \.$name
            \.$replace
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let wanted = (name?.isEmpty == false ? name! : file.filename)
        // The shortcut's file as a file of BAIJ STORE' own first (swept at launch).
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("wq-import-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let local = staging.appendingPathComponent("file")
        try file.data.write(to: local)
        let folder = self.folder, replace = self.replace, localPath = local.path
        let result = try await wqRun { wq_shortcut_save(localPath, folder, wanted, replace) }
        return .result(value: result.path ?? "")
    }
}

@available(iOS 16.0, *)
struct WQCopyIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy File or Folder"
    static let description = IntentDescription(
        "Copies a file or folder into another folder, also between apps. A name that is taken is kept and the copy gets a number. Needs Allow Shortcuts to Read Files + Allow Shortcuts to Change Files in BAIJ STORE' settings.",
        categoryName: "Files")
    static let openAppWhenRun = false

    @Parameter(title: "Item", description: "The full path of the file or folder.")
    var path: String

    @Parameter(title: "To Folder", description: "The full path of the folder to copy into.")
    var folder: String

    static var parameterSummary: some ParameterSummary { Summary("Copy \(\.$path) to \(\.$folder)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let path = self.path, folder = self.folder
        let result = try await wqRun { wq_shortcut_copy(path, folder) }
        return .result(value: result.path ?? "")
    }
}

@available(iOS 16.0, *)
struct WQMoveIntent: AppIntent {
    static let title: LocalizedStringResource = "Move File or Folder"
    static let description = IntentDescription(
        "Moves a file or folder into another folder. Nothing is replaced: if the name is taken there, the move is refused. Needs Allow Shortcuts to Read Files + Allow Shortcuts to Change Files in BAIJ STORE' settings.",
        categoryName: "Files")
    static let openAppWhenRun = false

    @Parameter(title: "Item", description: "The full path of the file or folder.")
    var path: String

    @Parameter(title: "To Folder", description: "The full path of the folder to move into.")
    var folder: String

    static var parameterSummary: some ParameterSummary { Summary("Move \(\.$path) to \(\.$folder)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let path = self.path, folder = self.folder
        let result = try await wqRun { wq_shortcut_move(path, folder) }
        return .result(value: result.path ?? "")
    }
}

@available(iOS 16.0, *)
struct WQRenameIntent: AppIntent {
    static let title: LocalizedStringResource = "Rename File or Folder"
    static let description = IntentDescription(
        "Gives a file or folder a new name. Needs Allow Shortcuts to Change Files in BAIJ STORE' settings.",
        categoryName: "Files")
    static let openAppWhenRun = false

    @Parameter(title: "Item", description: "The full path of the file or folder.")
    var path: String

    @Parameter(title: "New Name")
    var name: String

    static var parameterSummary: some ParameterSummary { Summary("Rename \(\.$path) to \(\.$name)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let path = self.path, name = self.name
        let result = try await wqRun { wq_shortcut_rename(path, name) }
        return .result(value: result.path ?? "")
    }
}

@available(iOS 16.0, *)
struct WQNewFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "New Folder"
    static let description = IntentDescription(
        "Makes a folder inside a folder. Needs Allow Shortcuts to Change Files in BAIJ STORE' settings.",
        categoryName: "Files")
    static let openAppWhenRun = false

    @Parameter(title: "Name")
    var name: String

    @Parameter(title: "In Folder", description: "The full path of the folder to make it in.")
    var folder: String

    static var parameterSummary: some ParameterSummary { Summary("New folder \(\.$name) in \(\.$folder)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let name = self.name, folder = self.folder
        let result = try await wqRun { wq_shortcut_new_folder(folder, name) }
        return .result(value: result.path ?? "")
    }
}

@available(iOS 16.0, *)
struct WQDeleteIntent: AppIntent {
    static let title: LocalizedStringResource = "Delete File or Folder"
    static let description = IntentDescription(
        "Deletes a file or a folder with everything in it. Files are kept in BAIJ STORE' Recently Deleted first. Needs Allow Shortcuts to Change Files and Allow Deleting in BAIJ STORE.",
        categoryName: "Files")
    static let openAppWhenRun = false

    @Parameter(title: "Item", description: "The full path of the file or folder.")
    var path: String

    static var parameterSummary: some ParameterSummary { Summary("Delete \(\.$path)") }

    func perform() async throws -> some IntentResult {
        let path = self.path
        _ = try await wqRun { wq_shortcut_delete(path) }
        return .result()
    }
}

@available(iOS 16.0, *)
struct WQCleanCachesIntent: AppIntent {
    static let title: LocalizedStringResource = "Clean App Caches"
    static let description = IntentDescription(
        "Clears Library/Caches and tmp of one app, like the Cache Cleaner, and gives the number of bytes freed. Needs Allow Shortcuts to Change Files and Allow Deleting in BAIJ STORE.",
        categoryName: "Apps")
    static let openAppWhenRun = false

    @Parameter(title: "App", description: "The app's bundle identifier, for example com.example.app.")
    var bundleID: String

    static var parameterSummary: some ParameterSummary { Summary("Clean the caches of \(\.$bundleID)") }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        let bundleID = self.bundleID
        let result = try await wqRun { wq_shortcut_clean_caches(bundleID) }
        return .result(value: Int(clamping: result.bytes))
    }
}

@available(iOS 16.0, *)
struct WQCleanAllCachesIntent: AppIntent {
    static let title: LocalizedStringResource = "Clean All App Caches"
    static let description = IntentDescription(
        "Clears Library/Caches and tmp of every app and app extension, like the Cache Cleaner, and gives the number of bytes freed. Apps that can't be cleaned are left out (see the Log in BAIJ STORE). Needs Allow Shortcuts to Change Files and Allow Deleting in BAIJ STORE.",
        categoryName: "Apps")
    static let openAppWhenRun = false

    static var parameterSummary: some ParameterSummary { Summary("Clean the caches of all apps") }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        let result = try await wqRun { wq_shortcut_clean_all_caches() }
        return .result(value: Int(clamping: result.bytes))
    }
}

@available(iOS 16.0, *)
struct WQBackUpAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Back Up App Data"
    static let description = IntentDescription(
        "Backs up an app's Documents and Library like Apps → Back Up, and gives the backup's folder. Needs Allow Shortcuts to Change Files in BAIJ STORE' settings.",
        categoryName: "Apps")
    static let openAppWhenRun = false

    @Parameter(title: "App", description: "The app's bundle identifier, for example com.example.app.")
    var bundleID: String

    static var parameterSummary: some ParameterSummary { Summary("Back up \(\.$bundleID)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let bundleID = self.bundleID
        let result = try await wqRun { wq_shortcut_backup_app(bundleID) }
        return .result(value: result.path ?? "")
    }
}

@available(iOS 16.0, *)
struct WQBackUpAppGroupIntent: AppIntent {
    static let title: LocalizedStringResource = "Back Up App Group"
    static let description = IntentDescription(
        "Backs up an App Group's folder like Apps → App Groups… → Back Up Data, and gives the backup's folder. Some apps keep most of their data in a group. Needs Allow Shortcuts to Change Files in BAIJ STORE' settings.",
        categoryName: "Apps")
    static let openAppWhenRun = false

    @Parameter(title: "App Group", description: "The group's identifier, for example group.com.example.app.")
    var groupID: String

    static var parameterSummary: some ParameterSummary { Summary("Back up the App Group \(\.$groupID)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let groupID = self.groupID
        let result = try await wqRun { wq_shortcut_backup_group(groupID) }
        return .result(value: result.path ?? "")
    }
}

@available(iOS 16.0, *)
struct WQListBackupsIntent: AppIntent {
    static let title: LocalizedStringResource = "List App Backups"
    static let description = IntentDescription(
        "Gives the folders of the backups BAIJ STORE holds for an app or an App Group, newest first. Nothing is changed. Needs Allow Shortcuts to Read Files in BAIJ STORE' settings.",
        categoryName: "Apps")
    static let openAppWhenRun = false

    @Parameter(title: "App or App Group",
               description: "The app's bundle identifier or the group's identifier, for example com.example.app or group.com.example.app.")
    var identifier: String

    static var parameterSummary: some ParameterSummary { Summary("List the backups of \(\.$identifier)") }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let identifier = self.identifier
        let result = try await wqRun { wq_shortcut_list_backups(identifier) }
        return .result(value: result.paths ?? [])
    }
}

@available(iOS 16.0, *)
struct WQRestoreBackupIntent: AppIntent {
    static let title: LocalizedStringResource = "Restore App Backup"
    static let description = IntentDescription(
        "Replaces the data of an app or App Group with one of its BAIJ STORE backups, like Restore in Apps, and gives the data folder. It does not ask: the current data is backed up first and put back if anything fails. Close the app first. A backup that is unverified or was changed after it was made is refused. Needs Allow Shortcuts to Change Files in BAIJ STORE' settings.",
        categoryName: "Apps")
    static let openAppWhenRun = false

    @Parameter(title: "Backup", description: "The backup's folder, as List App Backups or Back Up App Data gives it.")
    var backup: String

    static var parameterSummary: some ParameterSummary { Summary("Restore the backup \(\.$backup)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let backup = self.backup
        let result = try await wqRun { wq_shortcut_restore_backup(backup) }
        return .result(value: result.path ?? "")
    }
}
