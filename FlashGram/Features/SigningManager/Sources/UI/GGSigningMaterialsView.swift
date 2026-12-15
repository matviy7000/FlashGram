import Foundation
import GGCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct GGSigningMaterialsView: View {
    @ObservedObject var model: GGSigningMaterialsViewModel
    @ObservedObject var accountModel = GGSigningAccountViewModel.shared
    var showAccountLink = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var fileImport: GGSigningImportPresentation?
    private enum ImportKind { case certificate, profile }

    var body: some View {
        List {
            Section(footer: Text(GGStrings.SigningManager.appleDeveloperMaterials)) {
                if showAccountLink {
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
                }
                Link(destination: URL(string: "https://developer.apple.com/account/")!) {
                    Label(GGStrings.SigningManager.appleSignIn, systemImage: "person.crop.circle")
                }
            }
            Section(footer: Text(GGStrings.SigningManager.materialsNotice)) {
                Label(GGStrings.SigningManager.localMaterials, systemImage: "key.viewfinder").font(.headline)
                Text(GGStrings.SigningManager.certificateTrustNotice).font(.footnote).foregroundColor(.secondary)
            }
            if let operation = model.operation {
                Section {
                    HStack {
                        ProgressView()
                        Text(self.operationText(operation))
                    }
                    if operation == .reviewingCertificate || operation == .reviewingProfile {
                        Button(GGStrings.SigningManager.cancel) { model.discardReview() }
                    }
                }
            }
            Section(header: Text(GGStrings.SigningManager.certificates), footer: Text(GGStrings.SigningManager.keyStorageNotice)) {
                if model.certificates.isEmpty { Text(GGStrings.SigningManager.noCertificates).foregroundColor(.secondary) }
                ForEach(model.certificates) { certificate in
                    NavigationLink {
                        GGSigningCertificateView(model: model, id: certificate.id)
                    } label: {
                        GGSigningCertificateCard(certificate: certificate)
                    }
                }
                Button {
                    self.beginImport(.certificate)
                } label: {
                    Label(GGStrings.SigningManager.importCertificate, systemImage: "plus.circle")
                }.disabled(!model.canChooseFile)
            }
            Section(header: Text(GGStrings.SigningManager.profiles), footer: Text(GGStrings.SigningManager.profileImportNotice)) {
                if model.profiles.isEmpty { Text(GGStrings.SigningManager.noProfiles).foregroundColor(.secondary) }
                ForEach(model.profiles) { profile in
                    NavigationLink {
                        GGSigningProfileView(model: model, id: profile.id)
                    } label: {
                        GGSigningProfileCard(profile: profile)
                    }
                }
                Button {
                    self.beginImport(.profile)
                } label: {
                    Label(GGStrings.SigningManager.importProfile, systemImage: "doc.badge.plus")
                }.disabled(!model.canChooseFile || model.certificates.isEmpty)
                if model.certificates.isEmpty {
                    Text(GGStrings.SigningManager.profileRequiresCertificate).font(.footnote).foregroundColor(.secondary)
                }
            }
            if !model.ready && !model.isBusy {
                Section { Button(GGStrings.SigningManager.reloadMaterials) { model.load() } }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(GGStrings.SigningManager.certificateManager)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(GGSigningImportPresenter(presentation: $fileImport))
        // One sheet stays presented while password -> checking -> review content changes.
        .sheet(isPresented: Binding(get: { model.isPresentingReview }, set: { if !$0 { model.discardReview() } })) {
            GGSigningMaterialReview(model: model)
        }
        .alert(GGStrings.SigningManager.errorTitle, isPresented: Binding(get: {
            model.errorMessage != nil && !model.isPresentingReview
        }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(GGStrings.SigningManager.ok, role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .onAppear { model.load() }
        // Disappearance can mean a full-screen Files picker or a navigation push,
        // not cancellation. Sheet dismissal/Cancel and the owning controller close
        // the review explicitly; background clearing is handled at the manager root.
        .onChange(of: scenePhase) { phase in
            if phase == .active { model.load() }
        }
    }

    private func beginImport(_ kind: ImportKind) {
        guard let selection = model.beginFileSelection() else { return }
        let extensions = kind == .certificate ? ["p12", "pfx"] : ["mobileprovision"]
        fileImport = GGSigningImportPresentation(selection: selection, contentTypes: extensions.compactMap { UTType(filenameExtension: $0) } + [.data]) { outcome in
            switch outcome {
            case let .selected(url):
                if kind == .certificate { model.chooseCertificate(url, selection: selection) } else { model.reviewProfile(url, selection: selection) }
            case .cancelled: model.cancelFileSelection(selection)
            case .invalidSelection: model.filePickerFailed(GGSigningMaterialError.file, selection: selection)
            }
        }
    }

    private func operationText(_ operation: GGSigningMaterialsViewModel.Operation) -> String {
        switch operation {
        case .loading: return GGStrings.SigningManager.loadingMaterials
        case .reviewingCertificate, .reviewingProfile: return GGStrings.SigningManager.reviewingMaterial
        case .importing: return GGStrings.SigningManager.importingMaterial
        case .removing: return GGStrings.SigningManager.removingMaterial
        }
    }
}

@MainActor
private struct GGSigningMaterialReview: View {
    @ObservedObject var model: GGSigningMaterialsViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var password = ""

    var body: some View {
        NavigationView {
            List {
                if model.passwordRequest != nil {
                    Section(footer: Text(GGStrings.SigningManager.passwordNotice)) {
                        SecureField(GGStrings.SigningManager.pkcs12Password, text: $password)
                            .textContentType(nil)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .privacySensitive()
                        Button(GGStrings.SigningManager.reviewCertificate) {
                            model.reviewCertificate(password: password)
                            password = ""
                        }.disabled(model.isBusy || password.utf8.count > 4_096)
                    }
                }
                if model.passwordRequest == nil && model.pendingIdentity == nil && model.pendingProfile == nil && !model.isBusy {
                    Section { Text(GGStrings.SigningManager.profileImportNotice).foregroundColor(.secondary) }
                }
                if let identity = model.pendingIdentity {
                    Section {
                        GGSigningCertificateCard(certificate: identity.info)
                        GGSigningCertificateFacts(certificate: identity.info)
                        GGSigningField(title: GGStrings.SigningManager.certificateChain, value: String(identity.chain.count))
                    }
                    Section(footer: Text(GGStrings.SigningManager.keyStorageNotice)) {
                        Text(GGStrings.SigningManager.certificateTrustNotice).font(.footnote).foregroundColor(.secondary)
                        Button(GGStrings.SigningManager.importCertificate) { model.importCertificate() }.disabled(model.isBusy)
                    }
                }
                if let pending = model.pendingProfile {
                    Section {
                        GGSigningProfileCard(profile: pending.profile)
                        GGSigningProfileFacts(profile: pending.profile, certificates: model.certificates)
                    }
                    Section(footer: Text(GGStrings.SigningManager.profileImportNotice)) {
                        Button(GGStrings.SigningManager.importProfile) { model.importProfile() }.disabled(model.isBusy)
                    }
                }
                if model.isBusy {
                    Section {
                        HStack {
                            ProgressView()
                            Text(model.isMutating ? GGStrings.SigningManager.importingMaterial : GGStrings.SigningManager.reviewingMaterial)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(GGStrings.SigningManager.materialReview)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(GGStrings.SigningManager.cancel) {
                        password = ""
                        model.discardReview()
                    }.disabled(model.isMutating)
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(model.isMutating)
        .onDisappear { password = "" }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                password = ""
            }
        }
        .alert(GGStrings.SigningManager.errorTitle, isPresented: Binding(get: {
            model.errorMessage != nil && model.isPresentingReview
        }, set: { if !$0 && model.isPresentingReview { model.errorMessage = nil } })) {
            Button(GGStrings.SigningManager.ok, role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

@MainActor
private struct GGSigningCertificateView: View {
    @ObservedObject var model: GGSigningMaterialsViewModel
    let id: String
    @State private var confirmRemoval = false
    private var certificate: GGSigningCertificateInfo? { model.certificates.first(where: { $0.id == id }) }

    var body: some View {
        List {
            if let certificate {
                Section { GGSigningCertificateCard(certificate: certificate) }
                Section(footer: Text(GGStrings.SigningManager.certificateTrustNotice)) {
                    GGSigningCertificateFacts(certificate: certificate)
                    GGSigningField(title: GGStrings.SigningManager.imported, value: certificate.importedAt.formatted())
                }
                Section(footer: Text(GGStrings.SigningManager.certificateRemovalNotice)) {
                    Button(GGStrings.SigningManager.removeCertificate, role: .destructive) { confirmRemoval = true }
                        .disabled(!model.canChooseFile)
                }
            } else {
                Section { Text(GGStrings.SigningManager.materialNotAvailable).foregroundColor(.secondary) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(GGStrings.SigningManager.certificateDetails)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(GGStrings.SigningManager.certificateRemovalNotice, isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button(GGStrings.SigningManager.removeCertificate, role: .destructive) { model.removeCertificate(id: id) }
            Button(GGStrings.SigningManager.cancel, role: .cancel) { }
        }
    }
}

@MainActor
private struct GGSigningProfileView: View {
    @ObservedObject var model: GGSigningMaterialsViewModel
    let id: String
    @State private var confirmRemoval = false

    var body: some View {
        List {
            if let profile = model.profiles.first(where: { $0.id == id }) {
                Section { GGSigningProfileCard(profile: profile) }
                Section(footer: Text(GGStrings.SigningManager.profileImportNotice)) {
                    GGSigningProfileFacts(profile: profile, certificates: model.certificates)
                    GGSigningField(title: GGStrings.SigningManager.imported, value: profile.importedAt.formatted())
                    GGSigningField(title: "SHA-256", value: profile.id)
                }
                Section {
                    Button(GGStrings.SigningManager.removeProfile, role: .destructive) { confirmRemoval = true }
                        .disabled(!model.canChooseFile)
                }
            } else {
                Section { Text(GGStrings.SigningManager.materialNotAvailable).foregroundColor(.secondary) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(GGStrings.SigningManager.profileDetails)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(GGStrings.SigningManager.profileRemovalNotice, isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button(GGStrings.SigningManager.removeProfile, role: .destructive) { model.removeProfile(id: id) }
            Button(GGStrings.SigningManager.cancel, role: .cancel) { }
        }
    }
}

private struct GGSigningCertificateCard: View {
    let certificate: GGSigningCertificateInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(certificate.subject.isEmpty ? GGStrings.SigningManager.certificateDetails : certificate.subject, systemImage: "checkmark.seal")
                .font(.headline)
            Text(certificate.keyType == .rsa ? "RSA" : "EC").font(.caption).foregroundColor(.secondary)
            GGSigningExpiryIndicator(title: GGStrings.SigningManager.certificateExpiry, expiry: certificate.notValidAfter)
        }.padding(.vertical, 4)
    }
}

private struct GGSigningCertificateFacts: View {
    let certificate: GGSigningCertificateInfo
    var body: some View {
        GGSigningField(title: "SHA-256", value: certificate.id)
        GGSigningField(title: GGStrings.SigningManager.certificateStart, value: certificate.notValidBefore?.formatted() ?? GGStrings.SigningManager.unknown)
        GGSigningField(title: GGStrings.SigningManager.certificateExpiry, value: certificate.notValidAfter?.formatted() ?? GGStrings.SigningManager.unknown)
        GGSigningField(title: GGStrings.SigningManager.keyPair, value: GGStrings.SigningManager.keyPairProven)
        GGSigningField(title: GGStrings.SigningManager.appleTrust, value: GGStrings.SigningManager.notVerified)
        GGSigningField(title: GGStrings.SigningManager.signingEligibility, value: GGStrings.SigningManager.unknown)
    }
}

private struct GGSigningProfileCard: View {
    let profile: GGSigningImportedProfile
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(profile.metadata.name, systemImage: "doc.text").font(.headline)
            Text(profile.metadata.applicationIdentifier ?? GGStrings.SigningManager.unknown).font(.caption).foregroundColor(.secondary)
            GGSigningExpiryIndicator(title: GGStrings.SigningManager.profileExpiry, expiry: profile.metadata.expirationDate)
            Text(GGStrings.SigningManager.notVerified).font(.caption).foregroundColor(.secondary)
        }.padding(.vertical, 4)
    }
}

private struct GGSigningProfileFacts: View {
    let profile: GGSigningImportedProfile
    let certificates: [GGSigningCertificateInfo]
    var body: some View {
        GGSigningField(title: "UUID", value: profile.metadata.uuid)
        GGSigningField(title: GGStrings.SigningManager.teamIDs, value: profile.metadata.teamIdentifiers.joined(separator: ", "))
        GGSigningField(title: GGStrings.SigningManager.identifierPrefixes, value: profile.metadata.applicationIdentifierPrefixes.joined(separator: ", "))
        GGSigningField(title: GGStrings.SigningManager.profileCreated, value: profile.metadata.creationDate.formatted())
        GGSigningField(title: GGStrings.SigningManager.profileExpiry, value: profile.metadata.expirationDate.formatted())
        GGSigningField(title: GGStrings.SigningManager.cmsTrust, value: GGStrings.SigningManager.notVerified)
        GGSigningField(title: GGStrings.SigningManager.matchingCertificates, value: String(certificates.filter {
            profile.metadata.developerCertificateSHA256.contains($0.id)
        }.count))
        ForEach(profile.metadata.developerCertificateSHA256, id: \.self) { hash in
            GGSigningField(title: GGStrings.SigningManager.certificateHash, value: hash)
        }
    }
}

private struct GGSigningExpiryIndicator: View {
    let title: String
    let expiry: Date?
    var body: some View {
        TimelineView(.periodic(from: Date(), by: 60)) { context in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "clock.fill").foregroundColor(self.color(now: context.date)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(expiry?.formatted(.relative(presentation: .numeric)) ?? GGStrings.SigningManager.unknown)
                }
            }.font(.caption).accessibilityElement(children: .combine)
        }
    }

    private func color(now: Date) -> Color {
        switch GGSigningExpiryBand.value(expiry: expiry, now: now) {
        case .healthy: return .green
        case .soon: return .yellow
        case .urgent, .expired: return .red
        case .unknown: return .secondary
        }
    }
}
