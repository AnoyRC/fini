#if os(macOS)
import AppKit
import AuthenticationServices

/// Runs one Sign in with Apple request and hands back how it ended. The Mac
/// needs this because its sign-in button is fini's own (see `SignInPanel`);
/// on iPhone and iPad, Apple's button does this itself.
@MainActor
final class AppleSignInRequest: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {
    private let request: ASAuthorizationAppleIDRequest
    private var finish: CheckedContinuation<Result<ASAuthorization, any Error>, Never>?
    /// Keeps this object alive until Apple answers: the controller holds its
    /// delegate weakly.
    private var keepAlive: AppleSignInRequest?

    init(_ request: ASAuthorizationAppleIDRequest) {
        self.request = request
    }

    func run() async -> Result<ASAuthorization, any Error> {
        await withCheckedContinuation { continuation in
            finish = continuation
            keepAlive = self
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
    }

    private func end(_ result: Result<ASAuthorization, any Error>) {
        finish?.resume(returning: result)
        finish = nil
        keepAlive = nil
    }

    nonisolated func authorizationController(
        controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        MainActor.assumeIsolated { end(.success(authorization)) }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
        MainActor.assumeIsolated { end(.failure(error)) }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? NSWindow()
        }
    }
}
#endif
