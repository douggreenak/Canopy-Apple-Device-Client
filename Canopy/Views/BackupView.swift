import SwiftUI
import UniformTypeIdentifiers

// Port of web Settings → "Backup & Restore" (src/components/BackupSection.tsx).
// Export: a full, unencrypted JSON dump of the account (no passwords in it).
// Import: ERASES the account's data and restores from a dump. Both re-check the
// Canopy password; import also needs the PowerSchool password when the backup
// had PowerSchool sync enabled (it is never stored in a backup).

private struct BackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct BackupView: View {
    @Environment(CanopyStore.self) private var store

    @State private var showExport = false
    @State private var exportPassword = ""
    @State private var exportDoc: BackupFile?
    @State private var showExporter = false

    @State private var showPicker = false
    @State private var fileData: Data?
    @State private var fileName = ""
    @State private var hadPowerschool = false
    @State private var schoolNames: [String] = []
    @State private var showImport = false
    @State private var importPassword = ""
    @State private var psPassword = ""
    @State private var skipPS = false
    @State private var schoolPasswords: [String: String] = [:]

    @State private var busy = false
    @State private var error: String?
    @State private var toast: ToastMessage?

    var body: some View {
        List {
            Section {
                Text("Download everything in your account as one JSON file, or restore from one. The file is not encrypted and holds your classes, assignments, grades, exams, tasks and settings — but never your passwords. Keep it somewhere private.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("Export") {
                Button { exportPassword = ""; error = nil; showExport = true } label: {
                    Label("Export backup", systemImage: "square.and.arrow.up")
                }
            }
            Section {
                Button(role: .destructive) { showPicker = true } label: {
                    Label("Import backup…", systemImage: "square.and.arrow.down")
                }
            } header: { Text("Import") } footer: {
                Text("Importing erases everything currently in your account and replaces it with the backup.")
            }
        }
        .navigationTitle("Backup & Restore")
        .toast($toast)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["format"] as? String == "canopy-backup" else {
                toast = ToastMessage(text: "That isn't a Canopy backup file.", kind: .error); return
            }
            fileData = data; fileName = url.lastPathComponent
            let settings = obj["settings"] as? [String: Any]
            let ps = (settings?["powerschool"] as? [String: Any]) ?? (obj["powerschool"] as? [String: Any])
            hadPowerschool = ps != nil && ((ps?["url"] as? String)?.isEmpty == false || (ps?["username"] as? String)?.isEmpty == false)
            schoolNames = ((obj["schoolAccounts"] as? [[String: Any]]) ?? []).compactMap { $0["schoolName"] as? String }
            importPassword = ""; psPassword = ""; skipPS = false; schoolPasswords = [:]; error = nil
            showImport = true
        }
        .fileExporter(isPresented: $showExporter, document: exportDoc, contentType: .json,
                      defaultFilename: "canopy-backup-\(Self.dateStamp())") { r in
            if case .success = r { toast = ToastMessage(text: "Backup saved.", kind: .success) }
            exportDoc = nil
        }
        .sheet(isPresented: $showExport) { exportSheet }
        .sheet(isPresented: $showImport) { importSheet }
    }

    private static func dateStamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: .now)
    }

    private var exportSheet: some View {
        NavigationStack {
            Form {
                Section { SecureField("Canopy password", text: $exportPassword) } footer: {
                    Text("Enter your password to confirm it's you.")
                }
                if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
            }
            .navigationTitle("Export backup")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showExport = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Working…" : "Export") { runExport() }.disabled(exportPassword.isEmpty || busy)
                }
            }
        }
    }

    private var importSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text("This permanently erases everything in your account and replaces it with “\(fileName)”. This can't be undone — export a backup first if unsure.")
                        .foregroundStyle(.red).font(.subheadline)
                }
                if hadPowerschool {
                    Section {
                        SecureField("PowerSchool password", text: $psPassword).disabled(skipPS)
                        Toggle("Skip — turn PowerSchool sync off", isOn: $skipPS)
                    } header: { Text("PowerSchool") } footer: {
                        Text("This backup had PowerSchool sync enabled. The password isn't stored in backups.")
                    }
                }
                if !schoolNames.isEmpty {
                    Section("Other schools (optional)") {
                        ForEach(schoolNames, id: \.self) { n in
                            SecureField("\(n) password", text: Binding(get: { schoolPasswords[n] ?? "" }, set: { schoolPasswords[n] = $0 }))
                        }
                    }
                }
                Section { SecureField("Canopy password", text: $importPassword) }
                if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
            }
            .navigationTitle("Import backup")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showImport = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Working…" : "Erase & import", role: .destructive) { runImport() }
                        .disabled(importPassword.isEmpty || busy || (hadPowerschool && !skipPS && psPassword.isEmpty))
                }
            }
        }
    }

    private func runExport() {
        busy = true; error = nil
        Task {
            defer { busy = false }
            do {
                let data = try await APIClient.shared.exportBackup(password: exportPassword)
                exportPassword = ""
                exportDoc = BackupFile(data: data)
                showExport = false
                try? await Task.sleep(for: .milliseconds(400))
                showExporter = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func runImport() {
        guard let data = fileData else { return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            do {
                let r = try await APIClient.shared.importBackup(
                    password: importPassword, backup: data, powerschoolPassword: psPassword,
                    skipPowerschool: skipPS, schoolPasswords: schoolPasswords.filter { !$0.value.isEmpty })
                importPassword = ""; psPassword = ""; fileData = nil
                showImport = false
                await store.loadAll()
                await store.refreshSetupStatus()
                await store.refreshSettings()
                toast = ToastMessage(text: "Restored \(r.counts.classes) classes, \(r.counts.homework) assignments, \(r.counts.exams) exams, \(r.counts.tasks) tasks.", kind: .success)
            } catch {
                self.error = error.localizedDescription.contains("413") || error.localizedDescription.lowercased().contains("too large")
                    ? "That backup is too large to import from here." : error.localizedDescription
            }
        }
    }
}
