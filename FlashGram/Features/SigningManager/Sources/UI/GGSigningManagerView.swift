import Foundation
import GGCore
import SwiftUI
import UniformTypeIdentifiers
import UIKit

@MainActor
struct GGSigningManagerView: View {
    @ObservedObject var model: GGSigningViewModel
    @ObservedObject var materials = GGSigningMaterialsViewModel.shared
    @ObservedObject var accountModel = GGSigningAccountViewModel.shared
    @ObservedObject var reminders = GGSigningExpiryReminders.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var fileImport: GGSigningImportPresentation?
    @State private var showRenewalDevice = false

    var body: some View {
        NavigationView {
            List {
                Section {
                    Button(action: self.addApplication) {
                        Label(GGStrings.SigningManager.addApplication, systemImage: "plus")
                            .font(.headline)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.white)
                    .background(Color(red: 0.72, green: 0.07, blue: 0.24), in: Capsule())
                    .disabled(!model.canChooseFile)
                    .opacity(model.canChooseFile ? 1 : 0.52)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 7, leading: 0, bottom: 7, trailing: 0))
                }
                if let operation = model.operation {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                ProgressView()
                                Text(GGSigningUI.operationText(operation)).font(.subheadline)
                            }
                            if operation == .importing || operation == .provisioning || operation == .signing {
                                ProgressView(value: model.progress)
                                Button(GGStrings.SigningManager.cancel) { model.cancel() }
                            } else if operation == .exporting || operation == .installing {
                                Button(GGStrings.SigningManager.cancel) { model.cancel() }
                            }
                        }.padding(.vertical, 4)
                    }
                }
                Section(header: Text(GGStrings.SigningManager.applications), footer: Text(GGStrings.SigningManager.analysisNotice)) {
                    if let current = model.currentApplication {
                        NavigationLink {
                            GGSigningSelfApplicationView(model: model, current: current)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(GGStrings.SigningManager.currentApplication, systemImage: "bolt.circle.fill").font(.headline)
                                Text(GGStrings.SigningManager.versionBuild(version: current.version, build: current.build))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    if model.applications.isEmpty, model.currentApplication == nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(GGStrings.SigningManager.emptyLibrary).font(.headline)
                            Text(GGStrings.SigningManager.emptyLibraryInfo).font(.subheadline).foregroundColor(.secondary)
                        }.padding(.vertical, 8)
                    }
                    ForEach(model.listedApplications) { application in
                        NavigationLink {
                            GGSigningApplicationView(model: model, id: application.id)
                        } label: {
                            GGSigningApplicationCard(application: application, icon: model.icons[application.id], revision: model.revisions[application.id])
                        }
                    }
                    if !model.ready && !model.isBusy {
                        Button(GGStrings.SigningManager.retry) { model.load() }
                    }
                }
                Section(footer: Text(GGStrings.SigningManager.localSigningNotice)) {
                    NavigationLink {
                        GGSigningAccountView(accountModel: accountModel)
                    } label: {
                        HStack {
                            Label(GGStrings.SigningManager.appleAccountTitle, systemImage: "person.badge.key.fill")
                            Spacer()
                            Text(accountModel.account?.username ?? GGStrings.SigningManager.appleSignInButton)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    NavigationLink {
                        GGSigningMaterialsView(model: materials)
                    } label: {
                        Label(GGStrings.SigningManager.developerProfile, systemImage: "person.crop.circle.badge.checkmark")
                    }
                    if GGSigningOnDeviceInstaller.isAvailable {
                        Button(action: self.addPairing) {
                            Label(model.hasDevicePairing ? GGStrings.SigningManager.replacePairing : GGStrings.SigningManager.importPairing,
                                  systemImage: model.hasDevicePairing ? "iphone.gen3.circle.fill" : "iphone.gen3.circle")
                        }.disabled(!model.canChooseFile)
                    }
                    let expiringCount = model.expiringApplications.count
                    if expiringCount > 0 {
                        Button { self.showRenewalDevice = true } label: {
                            Label(GGStrings.SigningManager.localSigningRenewExpiring(count: expiringCount), systemImage: "arrow.clockwise")
                        }.disabled(!model.canChooseFile)
                    }
                    NavigationLink {
                        GGSigningSettingsView()
                    } label: {
                        Label(GGStrings.SigningManager.settings, systemImage: "slider.horizontal.3")
                    }
                }
                Section {
                    NavigationLink {
                        GGSigningHistoryView(model: model)
                    } label: {
                        Label(GGStrings.SigningManager.signingHistory, systemImage: "signature")
                    }
                    NavigationLink {
                        List {
                            let installed = model.applications.filter { model.installedInThisSession.contains($0.id) }
                            if installed.isEmpty {
                                Text(GGStrings.SigningManager.historyEmpty).foregroundColor(.secondary)
                            }
                            ForEach(installed) { application in
                                Label(application.mainBundle?.name ?? application.originalFilename, systemImage: "checkmark.circle")
                            }
                        }.navigationTitle(GGStrings.SigningManager.installHistory)
                    } label: {
                        Label(GGStrings.SigningManager.installHistory, systemImage: "clock")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(GGStrings.SigningManager.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(GGStrings.SigningManager.done) {
                        dismiss()
                    }.disabled(model.isMutating || materials.isMutating)
                }
            }
        }
        .navigationViewStyle(.stack)
        .modifier(GGSigningImportPresenter(presentation: $fileImport))
        .sheet(isPresented: $showRenewalDevice) {
            GGSigningDeviceForm(title: GGStrings.SigningManager.resignApplications,
                                deviceUDID: accountModel.suggestedDeviceUDID(pairingUDID: model.pairingDeviceID),
                                registeredDevices: accountModel.devices) { device in
                self.showRenewalDevice = false
                model.renewExpiringSignatures(deviceUDID: device)
            }
        }
        .sheet(item: $model.certificateRevocationPrompt) { prompt in
            GGSigningCertificateRevocationSheet(prompt: prompt) {
                model.certificateRevocationPrompt = nil
            }
        }
        .sheet(isPresented: Binding(get: { model.selectedIPA != nil }, set: { if !$0 { model.discardPending() } })) {
            if let url = model.selectedIPA {
                GGSigningImportReview(model: model, filename: url.lastPathComponent)
            }
        }
        // The picker delegate/dismantle callback owns this exact export token. A stale
        // dismissal must not remove the next export, nor release Files' source early.
        .sheet(item: GGSigningExportPicker.presentationBinding(model: model)) { document in
            GGSigningExportPicker(url: document.url, completion: { model.finishExport(id: document.id) })
                .interactiveDismissDisabled(true)
        }
        .alert(model.errorMessage == nil ? GGStrings.SigningManager.title : GGStrings.SigningManager.errorTitle,
               isPresented: Binding(get: { (model.errorMessage != nil || model.successMessage != nil) && model.selectedIPA == nil && model.export == nil && model.certificateRevocationPrompt == nil },
                                    set: { if !$0 { model.errorMessage = nil; model.successMessage = nil } })) {
            Button(GGStrings.SigningManager.ok, role: .cancel) { model.errorMessage = nil; model.successMessage = nil }
        } message: {
            Text(model.errorMessage ?? model.successMessage ?? "")
        }
        .onAppear { model.load(); model.updatePairingStatus(); materials.load(); accountModel.load(); reminders.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: GGSigningAutomaticRenewal.didRenew)) { _ in model.load(); materials.load() }
        .onChange(of: scenePhase) { phase in
            // No claim of unattended signing or continuous iOS background execution.
            if phase == .background {
                model.cancel()
                materials.close()
                accountModel.cancelOperation()
            } else if phase == .active {
                model.load()
                model.updatePairingStatus()
                materials.load()
                accountModel.load()
                reminders.refresh()
            }
        }
    }

    private func addApplication() {
        guard let selection = self.model.beginFileSelection() else { return }
        self.fileImport = GGSigningImportPresentation(selection: selection, contentTypes: [UTType(filenameExtension: "ipa") ?? .archive, .zip]) { outcome in
            switch outcome {
            case let .selected(url): self.model.chooseIPA(url, selection: selection)
            case .cancelled: self.model.cancelFileSelection(selection)
            case .invalidSelection: self.model.filePickerFailed(GGSigningError.invalidArchive, selection: selection)
            }
        }
    }

    private func addPairing() {
        guard let selection = self.model.beginFileSelection() else { return }
        let type = UTType(filenameExtension: "rppairing") ?? .data
        self.fileImport = GGSigningImportPresentation(selection: selection, contentTypes: [type]) { outcome in
            switch outcome {
            case let .selected(url): self.model.importPairing(url, selection: selection)
            case .cancelled: self.model.cancelFileSelection(selection)
            case .invalidSelection: self.model.filePickerFailed(GGSigningError.invalidArchive, selection: selection)
            }
        }
    }
}

@MainActor
private struct GGSigningSelfApplicationView: View {
    @ObservedObject var model: GGSigningViewModel
    @ObservedObject var accountModel = GGSigningAccountViewModel.shared
    let current: GGSigningSelfApplication
    @State private var showDeviceForm = false
    @State private var confirmInstallation = false

    var body: some View {
        List {
            Section {
                GGSigningField(title: GGStrings.SigningManager.bundleIdentifier, value: current.bundleIdentifier)
                Text(GGStrings.SigningManager.versionBuild(version: current.version, build: current.build))
                GGSigningField(title: GGStrings.SigningManager.signatureExpiry,
                               value: current.expiresAt?.formatted(date: .abbreviated, time: .shortened) ?? GGStrings.SigningManager.unknown)
            }
            if let operation = model.operation, operation == .provisioning || operation == .signing || operation == .exporting {
                Section {
                    Text(GGSigningUI.operationText(operation))
                    if operation == .provisioning || operation == .signing { ProgressView(value: model.progress) }
                    Button(GGStrings.SigningManager.cancel) { model.cancel() }
                }
            }
            Section(footer: Text(GGStrings.SigningManager.currentApplicationNotice)) {
                if GGSigningOnDeviceInstaller.isAvailable {
                    Button { confirmInstallation = true } label: {
                        Label(GGStrings.SigningManager.currentApplicationRenew, systemImage: "arrow.clockwise")
                    }.disabled(!model.canChooseFile || model.pairingDeviceID == nil)
                    if model.pairingDeviceID == nil {
                        Text(GGStrings.SigningManager.currentApplicationPairingRequired).font(.footnote).foregroundColor(.secondary)
                    }
                }
                Button { showDeviceForm = true } label: {
                    Label(GGStrings.SigningManager.currentApplicationExport, systemImage: "square.and.arrow.up")
                }.disabled(!model.canChooseFile)
                Button { model.exportInstalledApplication() } label: {
                    Label(GGStrings.SigningManager.exportOriginal, systemImage: "doc.badge.arrow.up")
                }.disabled(!model.canChooseFile)
                NavigationLink {
                    GGSigningAccountView(accountModel: accountModel)
                } label: {
                    HStack {
                        Label(GGStrings.SigningManager.appleAccountTitle, systemImage: "person.badge.key.fill")
                        Spacer()
                        Text(accountModel.account?.username ?? GGStrings.SigningManager.appleSignInButton)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                NavigationLink {
                    GGSigningMaterialsView(model: .shared)
                } label: {
                    Label(GGStrings.SigningManager.developerProfile, systemImage: "person.crop.circle.badge.checkmark")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(GGStrings.SigningManager.currentApplication)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showDeviceForm) {
            GGSigningDeviceForm(title: GGStrings.SigningManager.currentApplicationExport,
                                deviceUDID: accountModel.suggestedDeviceUDID(pairingUDID: model.pairingDeviceID),
                                registeredDevices: accountModel.devices) { device in
                showDeviceForm = false
                model.refreshCurrentApplication(install: false, deviceUDID: device)
            }
        }
        .confirmationDialog(GGStrings.SigningManager.currentApplicationConfirm, isPresented: $confirmInstallation, titleVisibility: .visible) {
            Button(GGStrings.SigningManager.currentApplicationRenew) {
                guard let device = model.pairingDeviceID else { return }
                model.refreshCurrentApplication(install: true, deviceUDID: device)
            }
            Button(GGStrings.SigningManager.cancel, role: .cancel) {}
        }
    }
}

@MainActor
private struct GGSigningApplicationCard: View {
    let application: GGSigningApplication
    let icon: UIImage?
    let revision: GGSigningLocalRevision?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Group {
                if let icon {
                    Image(uiImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: "app.dashed").font(.system(size: 28)).foregroundColor(.secondary)
                }
            }
            .frame(width: 52, height: 52)
            .background(Color(UIColor.tertiarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(application.mainBundle?.name ?? application.originalFilename).font(.headline)
                Text(application.mainBundle?.bundleIdentifier ?? "").font(.caption).foregroundColor(.secondary)
                    .lineLimit(2)
                if let main = application.mainBundle {
                    Text(GGStrings.SigningManager.versionBuild(version: main.version, build: main.build))
                        .font(.caption).foregroundColor(.secondary)
                }
                Label(revision == nil ? GGSigningUI.statusText(application.displayStatus(now: Date())) : GGStrings.SigningManager.localSigningStatus,
                      systemImage: revision == nil ? "questionmark.shield" : "checkmark.shield")
                    .font(.caption.weight(.semibold)).foregroundColor(.secondary)
            }
            if let expiry = revision?.expiresAt ?? application.mainBundle?.profile?.expirationDate {
                let remaining = expiry.timeIntervalSinceNow
                if remaining.isFinite, abs(remaining) < Double(Int32.max) {
                    let days = max(0, Int(ceil(remaining / 86_400)))
                    let tint: Color = days <= 1 ? .orange : .secondary
                    Label(days == 0 ? GGStrings.SigningManager.expired : GGStrings.SigningManager.expiryBadge(days: days.formatted()), systemImage: "clock")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(tint.opacity(0.16), in: Capsule())
                        .accessibilityLabel(revision == nil ? GGStrings.SigningManager.unverifiedExpiry(date: expiry.formatted(date: .abbreviated, time: .shortened)) : expiry.formatted(date: .abbreviated, time: .shortened))
                }
            }
        }.padding(.vertical, 6)
    }
}

@MainActor
private struct GGSigningImportReview: View {
    @ObservedObject var model: GGSigningViewModel
    let filename: String

    var body: some View {
        NavigationView {
            List {
                Section {
                    GGSigningField(title: GGStrings.SigningManager.originalFile, value: filename)
                    Text(GGStrings.SigningManager.confirmBeforeProcessing).font(.subheadline).foregroundColor(.secondary)
                }
                Section(footer: Text(GGStrings.SigningManager.importNotice)) {
                    Text(GGStrings.SigningManager.analysisNotice).font(.subheadline)
                    Button(GGStrings.SigningManager.addToLibrary) { model.addToLibrary() }
                        .disabled(model.isBusy)
                    if let operation = model.operation {
                        HStack {
                            ProgressView()
                            Text(GGSigningUI.operationText(operation)).font(.subheadline)
                        }
                        if operation == .importing { ProgressView(value: model.progress) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(GGStrings.SigningManager.importReview)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(GGStrings.SigningManager.cancel) {
                        if model.isBusy { model.cancel() } else { model.discardPending() }
                    }.disabled(model.isMutating)
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(model.isBusy)
        .alert(GGStrings.SigningManager.errorTitle, isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(GGStrings.SigningManager.ok, role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

@MainActor
private struct GGSigningApplicationView: View {
    @ObservedObject var model: GGSigningViewModel
    @ObservedObject var accountModel = GGSigningAccountViewModel.shared
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemoval = false
    @State private var confirmInstallation = false
    @State private var confirmSigningInstallation = false
    @State private var showDeviceForm = false

    private var application: GGSigningApplication? { model.applications.first(where: { $0.id == id }) }

    var body: some View {
        List {
            if let application {
                let revision = model.revisions[id]
                let canUseRevision = (revision?.expiresAt ?? .distantPast) > Date()
                if let operation = model.operation, operation == .provisioning || operation == .signing || operation == .installing {
                    Section {
                        Text(GGSigningUI.operationText(operation))
                        if operation == .provisioning || operation == .signing { ProgressView(value: model.progress) }
                        Button(GGStrings.SigningManager.cancel) { model.cancel() }
                    }
                }
                Section {
                    GGSigningApplicationCard(application: application, icon: model.icons[id], revision: revision)
                    GGSigningField(title: GGStrings.SigningManager.signatureStatus,
                                   value: revision == nil ? GGSigningUI.statusText(application.displayStatus(now: Date())) : GGStrings.SigningManager.localSigningStatus)
                    GGSigningField(title: GGStrings.SigningManager.installation,
                                   value: model.installedInThisSession.contains(application.id) ? GGStrings.SigningManager.installSuccess : GGStrings.SigningManager.unknown)
                    GGSigningField(title: GGStrings.SigningManager.lastSigning,
                                   value: (revision?.signedAt ?? application.lastSignedAt)?.formatted() ?? GGStrings.SigningManager.neverSigned)
                    GGSigningField(title: GGStrings.SigningManager.imported, value: application.importedAt.formatted())
                    GGSigningField(title: GGStrings.SigningManager.archiveSize, value: GGSigningUI.bytes(application.archiveBytes))
                    GGSigningField(title: GGStrings.SigningManager.expandedSize, value: GGSigningUI.bytes(application.expandedBytes))
                    GGSigningField(title: GGStrings.SigningManager.bundleCount, value: String(application.bundles.count))
                    GGSigningField(title: GGStrings.SigningManager.libraryCount, value: String(application.dynamicLibraries.count))
                    GGSigningField(title: "SHA-256", value: application.archiveSHA256)
                    if application.bundles.contains(where: { $0.slices.contains(where: { $0.encrypted }) }) || application.dynamicLibraries.contains(where: { $0.slices.contains(where: { $0.encrypted }) }) {
                        Label(GGStrings.SigningManager.encryptedNotice, systemImage: "lock.trianglebadge.exclamationmark")
                            .font(.footnote).foregroundColor(.orange)
                    }
                }
                Section(header: Text(GGStrings.SigningManager.bundles)) {
                    ForEach(application.bundles) { bundle in
                        NavigationLink { GGSigningBundleView(bundle: bundle) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(bundle.name)
                                Text(bundle.bundleIdentifier).font(.caption).foregroundColor(.secondary)
                                Text(bundle.path).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                    ForEach(application.dynamicLibraries) { binary in
                        VStack(alignment: .leading, spacing: 4) {
                            Label(binary.path, systemImage: "shippingbox")
                            Text(GGStrings.SigningManager.architectures(value: binary.slices.map { String(format: "0x%08x", $0.cpuType) }.joined(separator: ", ")))
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                Section(footer: Text(GGStrings.SigningManager.exportNotice)) {
                    Button { self.showDeviceForm = true } label: {
                        Label(revision == nil ? GGStrings.SigningManager.localSigningAction : GGStrings.SigningManager.refreshSingleApp,
                              systemImage: revision == nil ? "signature" : "arrow.clockwise")
                    }.disabled(!model.canChooseFile)
                    if GGSigningOnDeviceInstaller.isAvailable, (canUseRevision || GGSigningViewModel.canInstall(application)) {
                        Button { confirmInstallation = true } label: {
                            Label(GGStrings.SigningManager.installApp, systemImage: "square.and.arrow.down")
                        }.disabled(!model.canChooseFile)
                    }
                    if GGSigningOnDeviceInstaller.isAvailable, !canUseRevision, model.pairingDeviceID != nil {
                        Button { confirmSigningInstallation = true } label: {
                            Label(GGStrings.SigningManager.signAndInstall, systemImage: "checkmark.shield")
                        }.disabled(!model.canChooseFile)
                    }
                    Button { model.exportOriginal(id: id) } label: {
                        Label(GGStrings.SigningManager.exportOriginal, systemImage: "square.and.arrow.up")
                    }.disabled(!model.canChooseFile)
                    if canUseRevision {
                        Button { model.exportOriginal(id: id, signed: true) } label: {
                            Label(GGStrings.SigningManager.localSigningExport, systemImage: "doc.badge.arrow.up")
                        }.disabled(!model.canChooseFile)
                    }
                }
                Section {
                    Button(GGStrings.SigningManager.removeApplication, role: .destructive) { confirmRemoval = true }
                        .disabled(!model.canChooseFile)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(application?.mainBundle?.name ?? GGStrings.SigningManager.applications)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(GGStrings.SigningManager.removeConfirm, isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button(GGStrings.SigningManager.removeApplication, role: .destructive) { model.remove(id: id) }
            Button(GGStrings.SigningManager.cancel, role: .cancel) { }
        }
        .confirmationDialog(GGStrings.SigningManager.installConfirm, isPresented: $confirmInstallation, titleVisibility: .visible) {
            Button(GGStrings.SigningManager.installApp) { model.install(id: id) }
            Button(GGStrings.SigningManager.cancel, role: .cancel) { }
        }
        .confirmationDialog(GGStrings.SigningManager.signAndInstallConfirm, isPresented: $confirmSigningInstallation, titleVisibility: .visible) {
            Button(GGStrings.SigningManager.signAndInstall) { model.signAndInstall(id: id) }
            Button(GGStrings.SigningManager.cancel, role: .cancel) {}
        }
        .sheet(isPresented: $showDeviceForm) {
            let title = model.revisions[id] == nil ? GGStrings.SigningManager.localSigningAction : GGStrings.SigningManager.refreshSingleApp
            GGSigningDeviceForm(title: title,
                                deviceUDID: accountModel.suggestedDeviceUDID(pairingUDID: model.pairingDeviceID),
                                registeredDevices: accountModel.devices) { device in
                self.showDeviceForm = false
                model.signLocally(id: id, deviceUDID: device)
            }
        }
        .onChange(of: model.applications) { applications in
            if !applications.contains(where: { $0.id == id }) { dismiss() }
        }
    }
}

@MainActor
private struct GGSigningHistoryView: View {
    @ObservedObject var model: GGSigningViewModel

    private struct Entry: Identifiable {
        let name: String
        let event: GGSigningLocalRevision.Event
        var id: UUID { return self.event.id }
    }

    var body: some View {
        let entries = model.applications.flatMap { app in
            (model.revisions[app.id]?.events ?? []).map { Entry(name: app.mainBundle?.name ?? app.originalFilename, event: $0) }
        }.sorted { $0.event.signedAt > $1.event.signedAt }
        List {
            if entries.isEmpty { Text(GGStrings.SigningManager.historyEmpty).foregroundColor(.secondary) }
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name).font(.headline)
                    Text(entry.event.signedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline).foregroundColor(.secondary)
                    GGSigningField(title: GGStrings.SigningManager.signatureExpiry, value: entry.event.expiresAt.formatted(date: .abbreviated, time: .shortened))
                }
            }
        }.navigationTitle(GGStrings.SigningManager.signingHistory)
    }
}

@MainActor
private struct GGSigningDeviceForm: View {
    let title: String
    let registeredDevices: [GGSigningAppleDevice]
    let submit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var deviceUDID: String

    init(title: String, deviceUDID: String?, registeredDevices: [GGSigningAppleDevice] = [], submit: @escaping (String) -> Void) {
        self.title = title
        self.registeredDevices = registeredDevices
        self.submit = submit
        self._deviceUDID = State(initialValue: deviceUDID ?? "")
    }

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text(GGStrings.SigningManager.localSigningNotice)) {
                    TextField("UDID", text: $deviceUDID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if !registeredDevices.isEmpty {
                    Section(header: Text(GGStrings.SigningManager.registeredDevices)) {
                        ForEach(registeredDevices) { device in
                            Button {
                                deviceUDID = device.udid
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(device.name).foregroundColor(.primary)
                                        Text(device.udid).font(.caption.monospaced()).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if deviceUDID.caseInsensitiveCompare(device.udid) == .orderedSame {
                                        Image(systemName: "checkmark").foregroundColor(.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                    Button(self.title) { self.submit(self.deviceUDID) }
                        .disabled(self.deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle(self.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(GGStrings.SigningManager.cancel) { self.dismiss() }
                }
            }
        }.navigationViewStyle(.stack)
    }
}

@MainActor
private struct GGSigningCertificateRevocationSheet: View {
    let prompt: GGSigningViewModel.CertificateRevocationPrompt
    let onCancel: () -> Void
    @State private var selectedID: String

    init(prompt: GGSigningViewModel.CertificateRevocationPrompt, onCancel: @escaping () -> Void) {
        self.prompt = prompt
        self.onCancel = onCancel
        self._selectedID = State(initialValue: prompt.certificates.first?.id ?? "")
    }

    var body: some View {
        NavigationView {
            List {
                Section(footer: Text(GGStrings.SigningManager.certificateRevokeNotice)) {
                    Text(GGStrings.SigningManager.certificateLimitError)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Section(header: Text(GGStrings.SigningManager.certificates)) {
                    ForEach(prompt.certificates) { cert in
                        let certTitle = cert.machineName.map { "\(cert.name) — \($0)" } ?? cert.name
                        Button {
                            selectedID = cert.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(certTitle)
                                        .foregroundColor(.primary)
                                    if let exp = cert.expirationDate {
                                        Text(exp.formatted(date: .abbreviated, time: .omitted))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                if selectedID == cert.id {
                                    Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button(GGStrings.SigningManager.revokeAndContinue, role: .destructive) {
                        let chosen = selectedID
                        let retry = prompt.retry
                        onCancel()
                        retry(chosen)
                    }
                    .disabled(selectedID.isEmpty)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(GGStrings.SigningManager.certificateManager)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(GGStrings.SigningManager.cancel) { onCancel() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

@MainActor
private struct GGSigningBundleView: View {
    let bundle: GGSigningBundleMetadata

    var body: some View {
        List {
            Section {
                GGSigningField(title: GGStrings.SigningManager.bundleIdentifier, value: bundle.bundleIdentifier)
                GGSigningField(title: GGStrings.SigningManager.executable, value: bundle.executable)
                GGSigningField(title: GGStrings.SigningManager.resourceSeal, value: bundle.hasResourceSeal ? GGStrings.SigningManager.presentUnverified : GGStrings.SigningManager.absent)
            }
            if let profile = bundle.profile {
                Section(header: Text(GGStrings.SigningManager.profileMetadata), footer: Text(GGStrings.SigningManager.profileNotice)) {
                    GGSigningField(title: GGStrings.SigningManager.profileName, value: profile.name)
                    GGSigningField(title: "UUID", value: profile.uuid)
                    GGSigningField(title: GGStrings.SigningManager.teamIDs, value: profile.teamIdentifiers.joined(separator: ", "))
                    GGSigningField(title: GGStrings.SigningManager.identifierPrefixes, value: profile.applicationIdentifierPrefixes.joined(separator: ", "))
                    GGSigningField(title: GGStrings.SigningManager.applicationIdentifier, value: profile.applicationIdentifier ?? GGStrings.SigningManager.unknown)
                    GGSigningField(title: GGStrings.SigningManager.profileCreated, value: profile.creationDate.formatted())
                    GGSigningField(title: GGStrings.SigningManager.profileExpiry, value: profile.expirationDate.formatted())
                    GGSigningField(title: GGStrings.SigningManager.relativeExpiry, value: profile.expirationDate.formatted(.relative(presentation: .numeric)))
                    ForEach(profile.developerCertificateSHA256, id: \.self) { hash in
                        GGSigningField(title: GGStrings.SigningManager.certificateHash, value: hash)
                    }
                }
            } else {
                Section { Text(GGStrings.SigningManager.noEmbeddedProfile).foregroundColor(.secondary) }
            }
            ForEach(Array(bundle.slices.enumerated()), id: \.offset) { _, slice in
                Section(header: Text(GGStrings.SigningManager.architectures(value: String(format: "0x%08x", slice.cpuType)))) {
                    GGSigningField(title: GGStrings.SigningManager.codeSignature, value: slice.hasCodeSignature ? GGStrings.SigningManager.presentUnverified : GGStrings.SigningManager.absent)
                    GGSigningField(title: GGStrings.SigningManager.encryption, value: slice.encrypted ? GGStrings.SigningManager.encrypted : GGStrings.SigningManager.notEncrypted)
                    if slice.hasDEREntitlements { Text(GGStrings.SigningManager.derEntitlementsNotice).font(.footnote).foregroundColor(.secondary) }
                    ForEach(slice.entitlementKeys, id: \.self) { key in
                        Text(key).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    if slice.entitlementKeys.isEmpty { Text(GGStrings.SigningManager.noEntitlements).foregroundColor(.secondary) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(bundle.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct GGSigningSettingsView: View {
    @ObservedObject var reminders = GGSigningExpiryReminders.shared
    @ObservedObject var renewal = GGSigningAutomaticRenewal.shared
    @ObservedObject var accountModel = GGSigningAccountViewModel.shared

    var body: some View {
        List {
            Section(header: Text(GGStrings.SigningManager.accountSectionTitle)) {
                NavigationLink {
                    GGSigningAccountView(accountModel: accountModel)
                } label: {
                    HStack {
                        Label(GGStrings.SigningManager.appleAccountTitle, systemImage: "person.badge.key.fill")
                        Spacer()
                        Text(accountModel.account?.username ?? GGStrings.SigningManager.noAccount)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                GGSigningField(title: GGStrings.SigningManager.anisetteSectionTitle,
                               value: accountModel.preferences.serverURLString)
            }
            Section(header: Text(GGStrings.SigningManager.localStorage)) {
                Text(GGStrings.SigningManager.storageNotice)
                Text(GGStrings.SigningManager.archiveLimits).font(.footnote).foregroundColor(.secondary)
            }
            Section(header: Text(GGStrings.SigningManager.installation)) {
                Text(GGSigningOnDeviceInstaller.isAvailable ? GGStrings.SigningManager.localSigningNotice : GGStrings.SigningManager.installationUnavailable)
                    .foregroundColor(.secondary)
            }
            if renewal.supported {
                Section(footer: Text(GGStrings.SigningManager.automaticRenewalNotice)) {
                    Toggle(GGStrings.SigningManager.automaticRenewal, isOn: Binding(get: { renewal.enabled }, set: { renewal.setEnabled($0) }))
                }
            }
            Section(header: Text(GGStrings.SigningManager.expiryReminders), footer: Text(GGStrings.SigningManager.expiryRemindersNotice)) {
                Toggle(GGStrings.SigningManager.enableExpiryReminders, isOn: Binding(get: { reminders.enabled }, set: { reminders.setEnabled($0) }))
                if reminders.isUpdating {
                    HStack { ProgressView(); Text(GGStrings.SigningManager.updatingExpiryReminders) }
                } else {
                    Text(reminderStatus).font(.footnote).foregroundColor(.secondary)
                }
                if reminders.state == .denied {
                    Button(GGStrings.SigningManager.openNotificationSettings) {
                        let address: String
                        if #available(iOS 16.0, *) { address = UIApplication.openNotificationSettingsURLString }
                        else { address = UIApplication.openSettingsURLString }
                        if let url = URL(string: address) { UIApplication.shared.open(url) }
                    }
                }
                Button(GGStrings.SigningManager.refreshExpiryReminders) { reminders.refresh() }
                    .disabled(reminders.isUpdating)
            }
            Section {
                Link("SideStore", destination: URL(string: "https://github.com/SideStore/SideStore")!)
                Text(GGStrings.SigningManager.sideStoreNotice).font(.footnote).foregroundColor(.secondary)
                NavigationLink("ZIPFoundation · MIT") {
                    ScrollView { Text(GGSigningZIPLicense.text).font(.footnote).textSelection(.enabled).padding() }
                        .navigationTitle("ZIPFoundation")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(GGStrings.SigningManager.settings)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var reminderStatus: String {
        switch reminders.state {
        case .off: return GGStrings.SigningManager.expiryRemindersOff
        case .waitingForMaterials: return GGStrings.SigningManager.expiryRemindersWaiting
        case .scheduled: return GGStrings.SigningManager.expiryRemindersScheduled(count: reminders.scheduledCount)
        case .limited: return GGStrings.SigningManager.expiryRemindersLimited(count: reminders.scheduledCount, deferred: String(reminders.deferredCount))
        case .denied: return GGStrings.SigningManager.expiryRemindersDenied
        case .failed: return GGStrings.SigningManager.expiryRemindersFailed
        }
    }
}

struct GGSigningField: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.subheadline).textSelection(.enabled)
        }.padding(.vertical, 2)
    }
}
