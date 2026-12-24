import CoreTesting
import Foundation
import Testing

/// A route not in `contracts/openapi.yaml` is not one an app may rely on (AGENTS.md §6): every one this step's client calls must be there.
struct ContractRouteTests {
    @Test func everyRouteThisClientCallsIsInTheContract() throws {
        let spec = String(decoding: try Fixtures.repositoryBytes("contracts/openapi.yaml"), as: UTF8.self)
        for path in [
            "/api/config", "/api/auth/login", "/api/auth/google", "/api/auth/refresh", "/api/auth/logout", "/api/auth/me",
            "/api/auth/sessions", "/api/auth/register", "/api/auth/verify-email", "/api/auth/resend-verification",
            "/api/auth/forgot-password", "/api/auth/reset-password", "/api/auth/mil/request", "/api/auth/mil/verify", "/api/lz",
            "/api/routes", "/api/pointsets", "/api/briefs", "/api/threatsets", "/api/aircraft-profiles", "/api/sync/changes",
            "/api/threat-mask", "/api/threats-kmz", "/api/generate-excel", "/api/overlay-jobs", "/api/overlay-jobs/{job_id}",
            "/api/overlay-jobs/{job_id}/pieces", "/api/overlay-jobs/{job_id}/start", "/api/overlay-jobs/{job_id}/file/{token}",
        ] {
            #expect(spec.contains("\n  \(path):"), "\(path) is not in contracts/openapi.yaml")
        }
    }
}
