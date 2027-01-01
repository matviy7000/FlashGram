import Foundation
import GGCore
import SwiftUI

@MainActor
struct GGSigningAccountView: View {
    @ObservedObject var accountModel: GGSigningAccountViewModel
    @State private var email = ""
    @State private var password = ""
    @State private var twoFactorCode = ""
    @State private var confirmSignOut = false
    @State private var serverAddress = ""

    var body: some View {
        List {
            if let account = accountModel.account {
                self.signedInSection(account: account)
                self.teamsAndDevicesSection
            } else if accountModel.twoFactorChallenge != nil {
                self.twoFactorSection
            } else {
                self.signInSection
            }
            if accountModel.twoFactorChallenge == nil {
                self.anisetteSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(GGStrings.SigningManager.appleAccountTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            accountModel.load()
            if !accountModel.isBusy { accountModel.errorMessage = nil }
            if email.isEmpty { email = accountModel.lastUsername ?? "" }
            serverAddress = accountModel.preferences.serverURLString
        }
        .confirmationDialog(GGStrings.SigningManager.appleSignOutConfirm, isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button(GGStrings.SigningManager.appleSignOut, role: .destructive) {
                password = ""
                accountModel.signOut()
                if email.isEmpty { email = accountModel.lastUsername ?? "" }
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

    private var anisetteSection: some View {
        Section(header: Text(GGStrings.SigningManager.anisetteServerTitle)) {
            Menu {
                ForEach(GGSigningAnisetteConfiguration.knownServers.indices, id: \.self) { index in
                    let server = GGSigningAnisetteConfiguration.knownServers[index]
                    Button {
                        accountModel.updateAnisetteServerURL(server.url.absoluteString)
                        serverAddress = accountModel.preferences.serverURLString
                    } label: {
                        Label(server.name, systemImage: accountModel.preferences.anisetteConfiguration.baseURL == server.url ? "checkmark" : "network")
                    }
                }
            } label: {
                HStack {
                    Text(GGStrings.SigningManager.anisetteServerTitle)
                    Spacer()
                    Text(accountModel.preferences.anisetteConfiguration.baseURL.host ?? "").foregroundColor(.secondary)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
            }
            .disabled(accountModel.isBusy)
            TextField(GGStrings.SigningManager.anisetteServerURL, text: $serverAddress)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(accountModel.isBusy)
            Button(GGStrings.SigningManager.anisetteSaveServer) {
                accountModel.updateAnisetteServerURL(serverAddress)
                serverAddress = accountModel.preferences.serverURLString
            }
            .disabled(accountModel.isBusy || serverAddress == accountModel.preferences.serverURLString)
            Button(GGStrings.SigningManager.anisetteTestServer) { accountModel.checkAnisetteServer() }
                .disabled(accountModel.isBusy)
            if let message = accountModel.anisetteCheckMessage {
                Text(message).font(.footnote).foregroundColor(.secondary)
            }
            Button(GGStrings.SigningManager.anisetteResetIdentity) { accountModel.resetAnisetteIdentity() }
                .disabled(accountModel.isBusy)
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
    private var twoFactorSection: some View {
        Section(header: Text(GGStrings.SigningManager.twoFactorTitle)) {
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
                HStack(spacing: 10) {
                    ProgressView()
                    Text(GGStrings.SigningManager.appleSigningIn)
                    Spacer()
                    Button(GGStrings.SigningManager.cancel) {
                        twoFactorCode = ""
                        accountModel.dismissTwoFactor()
                    }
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

                Button(GGStrings.SigningManager.cancel, role: .destructive) {
                    twoFactorCode = ""
                    accountModel.dismissTwoFactor()
                }
            }
        }
    }
}
