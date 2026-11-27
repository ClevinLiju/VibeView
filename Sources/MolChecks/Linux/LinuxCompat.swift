// Linux-only shims for the shared check sources (this directory is excluded from the macOS build).
import Foundation
@_exported import FoundationNetworking   // URLSession & co. live here on Linux (ComputeChecks+Live)

/// CoreFoundation's wall clock (not exported by swift-corelibs-foundation).
func CFAbsoluteTimeGetCurrent() -> Double { Date.timeIntervalSinceReferenceDate }
