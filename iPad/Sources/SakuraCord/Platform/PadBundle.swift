import Foundation

extension Bundle {
    /// The Mac app's resources are in a package bundle; here they are in the app itself.
    nonisolated static let module = Bundle.main
}
