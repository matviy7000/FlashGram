import Foundation
import GGCore
import SwiftUI

@MainActor
struct GGSigningAccountView: View {
    @ObservedObject var accountModel: GGSigningAccountViewModel
    @ObservedObject var materials = GGSigningMaterialsViewModel.shared
    @State private var email = ""
    @State private var password = ""
    @State private var twoFactorCode = ""
    @State private var serverURLDraft = ""
    @State private var confirmSignOut = false

    var body: some View {
        List {
            if let account = accountModel.account {
                self.signedInSection(account: account)
                self.teamsAndDevicesSection
            } else {
                self.signInSection
            }
            self.anisetteSection
            Section {
                NavigationLink {
                    GGSigningMaterialsView(model: materials, showAccountLink: false)
                } label: {
                    Label(GGStrings.SigningManager.localMaterials, systemImage: "key.viewfinder")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(GGStrings.SigningManager.appleAccountTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            accountModel.load()
            serverURLDraft = accountModel.preferences.serverURLString
        }
        .sheet(isPresented: Binding(
            get: { accountModel.twoFactorChallenge != nil },
            set: { if !$0 { accountModel.dismissTwoFactor() } }
        )) {
            self.twoFactorSheet
        }
        .confirmationDialog(GGStrings.SigningManager.appleSignOutConfirm, isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button(GGStrings.SigningManager.appleSignOut, role: .destructive) {
                password = ""
                accountModel.signOut()
            }
            Button(GGStrings.SigningManager.cancel, role: .cancel) {}
        }
        .alert(GGStrings.SigningManager.errorTitle, isPresented: Binding(
            get: { accountModel.errorMessage != nil && accountModel.twoFactorChallenge == nil },
            set: { if !$0 { accountModel.errorMessage = nil } }
        )) {
            Button(GGStrings.SigningManager.ok, role: .cancel) { accountModel.errorMessage = nil }
        } message: {
            Text(accountModel.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var signInSection: some View {
        Section(header: Text(GGStrings.SigningManager.accountSectionTitle),
                footer: Text(GGStrings.SigningManager.appleAuthNotice)) {
            TextField(GGStrings.SigningManager.appleIDEmail, text: $email)
                .keyboardType(.emailAddress)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(accountModel.isBusy)

            SecureField(GGStrings.SigningManager.appleIDPassword, text: $password)
                .textContentType(.password)
                .disabled(accountModel.isBusy)

            if accountModel.isBusy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(GGStrings.SigningManager.appleSigningIn).font(.subheadline)
                    Spacer()
                    Button(GGStrings.SigningManager.cancel) { accountModel.cancelOperation() }
                }
            } else {
                Button {
                    let submittedPassword = password
                    password = ""
                    accountModel.signIn(username: email, password: submittedPassword)
                } label: {
                    Label(GGStrings.SigningManager.appleSignInButton, systemImage: "person.badge.key.fill")
                }
                .disabled(email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func signedInSection(account: GGSigningAppleAccount) -> some View {
        Section(header: Text(GGStrings.SigningManager.accountSectionTitle)) {
            VStack(alignment: .leading, spacing: 4) {
                if let dev = accountModel.developer, dev.displayName != account.username {
                    Text(dev.displayName).font(.headline)
                }
                Text(account.username).font(.subheadline).foregroundColor(.secondary).textSelection(.enabled)
            }
            Toggle(GGStrings.SigningManager.autoProvisionToggle, isOn: Binding(
                get: { accountModel.preferences.autoProvision },
                set: { accountModel.setAutoProvision($0) }
            ))
            .disabled(accountModel.isBusy)
            if accountModel.isBusy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(GGStrings.SigningManager.loading).font(.subheadline)
                    Spacer()
                    Button(GGStrings.SigningManager.cancel) { accountModel.cancelOperation() }
                }
            } else {
                Button {
                    accountModel.refreshPortalMetadata()
                } label: {
                    Label(GGStrings.SigningManager.refreshAccountTeams, systemImage: "arrow.clockwise")
                }
            }
            Button(GGStrings.SigningManager.appleSignOut, role: .destructive) {
                confirmSignOut = true
            }
            .disabled(accountModel.isBusy)
        }
    }

    @ViewBuilder
    private var teamsAndDevicesSection: some View {
        if !accountModel.teams.isEmpty {
            Section(header: Text(GGStrings.SigningManager.teamSelection)) {
                ForEach(accountModel.teams) { team in
                    let isSelected = (accountModel.selectedTeam?.id == team.id)
                    Button {
                        accountModel.selectTeam(team.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(team.name).foregroundColor(.primary)
                                Text("\(team.id) · \(team.kind.rawValue.capitalized)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark").foregroundColor(.accentColor)
                            }
                        }
                    }
                    .disabled(accountModel.isBusy)
                }
            }
        }
        if !accountModel.devices.isEmpty {
            Section(header: Text(GGStrings.SigningManager.registeredDevices)) {
                ForEach(accountModel.devices) { device in
                    let isPreferred = accountModel.preferences.preferredDeviceUDID?.caseInsensitiveCompare(device.udid) == .orderedSame
                    Button {
                        accountModel.selectPreferredDevice(device.udid)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(device.name).foregroundColor(.primary)
                                Text(device.udid).font(.caption.monospaced()).foregroundColor(.secondary)
                            }
                            Spacer()
                            if isPreferred {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var anisetteSection: some View {
        Section(header: Text(GGStrings.SigningManager.anisetteSectionTitle),
                footer: Text(GGStrings.SigningManager.anisetteNotice)) {
            TextField(GGStrings.SigningManager.anisetteServerURL, text: $serverURLDraft)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit {
                    accountModel.updateAnisetteServerURL(serverURLDraft)
                    serverURLDraft = accountModel.preferences.serverURLString
                }

            if serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines) != accountModel.preferences.serverURLString {
                Button(GGStrings.SigningManager.done) {
                    accountModel.updateAnisetteServerURL(serverURLDraft)
                    serverURLDraft = accountModel.preferences.serverURLString
                }
            }

            Menu {
                ForEach(GGSigningAnisetteConfiguration.knownServers, id: \.url.absoluteString) { preset in
                    Button(preset.name) {
                        serverURLDraft = preset.url.absoluteString
                        accountModel.updateAnisetteServerURL(preset.url.absoluteString)
                    }
                }
            } label: {
                Label(GGStrings.SigningManager.anisettePresets, systemImage: "server.rack")
            }

            Button(GGStrings.SigningManager.anisetteResetIdentity) {
                accountModel.resetAnisetteIdentity()
            }
            .disabled(accountModel.isBusy)
        }
    }

    @ViewBuilder
    private var twoFactorSheet: some View {
        NavigationView {
            Form {
                Section {
                    Text(accountModel.twoFactorChallenge?.method == .sms
                         ? GGStrings.SigningManager.twoFactorPromptSMS
                         : GGStrings.SigningManager.twoFactorPromptDevice)
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    TextField(GGStrings.SigningManager.twoFactorCodePlaceholder, text: $twoFactorCode)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.title3.monospaced())
                        .disabled(accountModel.isBusy)

                    if let error = accountModel.errorMessage {
                        Text(error).font(.footnote).foregroundColor(.red)
                    }
                }

                Section {
                    if accountModel.isBusy {
                        HStack {
                            ProgressView()
                            Text(GGStrings.SigningManager.appleSigningIn)
                        }
                    } else {
                        Button(GGStrings.SigningManager.twoFactorSubmit) {
                            let submitted = twoFactorCode
                            twoFactorCode = ""
                            accountModel.submitTwoFactorCode(submitted)
                        }
                        .disabled(twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines).count != 6)

                        Button(GGStrings.SigningManager.twoFactorSendSMS) {
                            accountModel.requestSMSCode()
                        }
                    }
                }
            }
            .navigationTitle(GGStrings.SigningManager.twoFactorTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(GGStrings.SigningManager.cancel) {
                        twoFactorCode = ""
                        accountModel.dismissTwoFactor()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
