//
//  GeoGarageLoginView.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-04-05.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import SwiftUI
import AuthenticationServices

@MainActor
struct GeoGarageLoginView: View {
  @State private var viewModel: GeoGarageLoginViewModel

  @Environment(\.marineTheme) private var marineTheme
  @ScaledMetric(relativeTo: .body) private var scaleFactor: CGFloat = 1.0
  @Environment(\.dismiss) private var dismiss

  @Environment(GeoGarageAuthService.self) private var authService
  @Environment(GeoGarageSessionService.self) private var geoGarageSessionService
  @Environment(MessageService.self) private var messageService
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession

  @State private var showLogoutConfirmation = false

  init(
    offlineMapManager: OfflineMapManager,
    partnerSecretService: GeoGaragePartnerSecretServiceProtocol,
    keychainManager: any KeychainManaging,
    downloadRepository: (any GeoGarageDownloadRepositoryProtocol)? = nil,
    context: GeoGarageLoginContext = .initialSetup
  ) {
    _viewModel = State(
      wrappedValue: GeoGarageLoginViewModel(
        offlineMapManager: offlineMapManager,
        partnerSecretService: partnerSecretService,
        downloadRepository: downloadRepository,
        context: context,
        keychainManager: keychainManager
      )
    )
  }

  var body: some View {
    ScrollView {
      VStack(spacing: MarineTheme.Spacing.extraLarge) {

        // Header
        VStack(spacing: MarineTheme.Spacing.small) {
          Image("GeoGarageLogo")
            .resizable()
            .scaledToFit()
            .frame(height: 44)
        }
        .padding(.top, MarineTheme.Spacing.extraLarge)

        switch viewModel.viewState(authService: authService) {
        case .checking:
          ProgressView()
            .controlSize(.large)
            .padding(.top, MarineTheme.Spacing.extraLarge)
        case .authenticated:
          authenticatedView()
        case .authenticationError(let error):
          authenticationErrorView(error: error)
        case .unauthenticated(let error):
          unauthenticatedView(error: error)
        }

        Spacer(minLength: MarineTheme.Spacing.extraLarge)
      }
      .padding(.horizontal)
    }
    .background(marineTheme.colors.panelBackground)
    .navigationTitle(viewModel.isAuthenticated == true ? "GeoGarage Account" : "GeoGarage Login")
    .task {
      await viewModel.refreshAuthenticationStatus()
    }
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(viewModel.isLoading)
    .interactiveDismissDisabled(viewModel.isLoading)
    .overlay {
      if viewModel.isLoading {
        ZStack {
          marineTheme.colors.overlay.ignoresSafeArea()
          ProgressView()
            .controlSize(.large)
            .tint(marineTheme.colors.onPrimary)
        }
      }
    }
    .onDisappear {
      viewModel.cancelLogin()
    }
    .alert("Log Out", isPresented: $showLogoutConfirmation) {
      Button("Cancel", role: .cancel) {}
      Button("Log Out", role: .destructive, action: performLogout)
    } message: {
      if viewModel.hasOfflineCharts {
        Text("You have ^[\(viewModel.offlineChartsCount) offline chart](inflect: true) downloaded with this account. If you log out, your offline charts will be deleted. Are you sure you want to log out?")
      } else {
        Text("Are you sure you want to log out of your GeoGarage account?")
      }
    }
  }

  // MARK: - State Views

  private func authenticatedView() -> some View {
    VStack(spacing: MarineTheme.Spacing.large) {
      accountInfoView()
        .padding(MarineTheme.Spacing.medium)
        .background(marineTheme.colors.surfaceBackground)
        .cornerRadius(12)

      Button(action: initiateLogout) {
        Text("Log Out")
      }
      .buttonStyle(MarinePrimaryButtonStyle(isDestructive: true, minHeight: marineTheme.minTouchTarget * scaleFactor))

      if let accountURL = viewModel.accountManagementURL(authService: authService) {
        Link("My Account", destination: accountURL)
          .buttonStyle(.borderless)
          .tint(marineTheme.colors.primary)
          .padding(.top, MarineTheme.Spacing.small)
      }
    }
  }

  private func authenticationErrorView(error: String) -> some View {
    VStack(spacing: MarineTheme.Spacing.large) {
      accountInfoView()

      VStack(spacing: MarineTheme.Spacing.small) {
        Text("Authentication Error")
          .font(.headline)
          .foregroundColor(marineTheme.colors.error)
        Text(error)
          .font(.footnote)
          .foregroundColor(marineTheme.colors.error)
          .multilineTextAlignment(.center)
      }

      VStack(spacing: MarineTheme.Spacing.medium) {
        signInButton()

        Button(action: initiateLogout) {
          Text("Log Out")
        }
        .buttonStyle(MarinePrimaryButtonStyle(isDestructive: true, minHeight: marineTheme.minTouchTarget * scaleFactor))
      }
    }
  }

  private func unauthenticatedView(error: String?) -> some View {
    VStack(spacing: MarineTheme.Spacing.extraLarge) {
      VStack(spacing: MarineTheme.Spacing.medium) {
        Text("Sign in on accounts.geogarage.com to stream and download your GeoGarage charts. Sillage never sees your password.")
          .marineFont(.body)
          .foregroundColor(.secondary)
          .multilineTextAlignment(.center)

        if let error {
          Text(error)
            .marineFont(.body)
            .foregroundColor(marineTheme.colors.destructive)
            .multilineTextAlignment(.center)
        }

        signInButton()

        VStack(spacing: MarineTheme.Spacing.medium) {
          if let createAccountURL = viewModel.createAccountURL(authService: authService) {
            Link("Create a GeoGarage Account", destination: createAccountURL)
              .buttonStyle(.borderless)
              .tint(marineTheme.colors.primary)
          }

          if let discoverURL = viewModel.discoverURL(authService: authService) {
            Link("Discover GeoGarage", destination: discoverURL)
              .buttonStyle(.borderless)
              .tint(marineTheme.colors.primary)
          }
        }
        .padding(.top, MarineTheme.Spacing.large)
      }
    }.padding(.top, MarineTheme.Spacing.small)
  }

  // MARK: - Actions

  private func startSignIn() {
    // The sign-in page opens in the system browser (ASWebAuthenticationSession, RFC 8252):
    // Sillage never sees the GeoGarage password.
    let loginVM = self.viewModel
    let auth = self.authService
    let messages = self.messageService
    let sessionService = self.geoGarageSessionService
    let presenter = WebAuthenticationSessionPresenter(session: webAuthenticationSession)
    let dismissAction = self.dismiss

    Task { @MainActor [weak loginVM, weak auth, weak messages, weak sessionService] in
      guard let loginVM, let auth, let messages else { return }
      let success = await loginVM.login(
        authService: auth,
        messageService: messages,
        presenter: presenter
      )
      if success {
        sessionService?.handleLoginSuccess(
          context: loginVM.context,
          availableLayers: loginVM.availableLayers
        )
        dismissAction()
      }
    }
  }

  private func initiateLogout() {
    showLogoutConfirmation = true
  }

  private func performLogout() {
    let loginVM = self.viewModel
    let sessionService = self.geoGarageSessionService
    let messages = self.messageService

    Task { @MainActor [weak loginVM, weak sessionService, weak messages] in
      guard let loginVM, let sessionService, let messages else { return }
      await loginVM.performLogout(
        sessionService: sessionService,
        messageService: messages
      )
    }
  }

  // MARK: - Components

  private func signInButton() -> some View {
    VStack(spacing: MarineTheme.Spacing.small) {
      Button(action: startSignIn) {
        Text("Sign in with GeoGarage")
      }
      .buttonStyle(MarinePrimaryButtonStyle(isDestructive: false, minHeight: marineTheme.minTouchTarget * scaleFactor))
      .disabled(viewModel.isLoading || !authService.isGeoGarageConfigured)

      if !authService.isGeoGarageConfigured {
        Text("GeoGarage is unavailable: no client ID is configured in this build.")
          .marineFont(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }
    }
  }

  private func accountInfoView() -> some View {
    HStack(spacing: MarineTheme.Spacing.medium) {
      Image(systemName: "person.crop.circle.fill")
        .font(.system(size: 40))
        .foregroundColor(marineTheme.colors.primary)

      VStack(alignment: .leading, spacing: MarineTheme.Spacing.tiny) {
        Text("Account Connected")
          .marineFont(.headline)
          .foregroundColor(.primary)
        Text("Manage your subscriptions on accounts.geogarage.com.")
          .marineFont(.subheadline)
          .foregroundColor(.secondary)
      }

      Spacer()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Standard Button Style

private struct MarinePrimaryButtonStyle: ButtonStyle {
  @Environment(\.marineTheme) private var marineTheme

  let isDestructive: Bool
  let minHeight: CGFloat

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .fontWeight(.bold)
      .frame(maxWidth: .infinity, minHeight: minHeight)
      .background(isDestructive ? marineTheme.colors.destructiveBackground : marineTheme.colors.primary)
      .foregroundColor(isDestructive ? marineTheme.colors.error : marineTheme.colors.onPrimary)
      .cornerRadius(MarineTheme.Metrics.cornerRadius)
      .opacity(configuration.isPressed ? 0.7 : 1.0)
  }
}

#Preview {
  // NavigationStack {
  //   GeoGarageLoginView(...)
  // }
  EmptyView() // Preview disabled due to missing DI in preview context
}
