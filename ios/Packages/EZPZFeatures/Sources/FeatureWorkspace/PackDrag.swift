import CoreDocuments
import Foundation
import UniformTypeIdentifiers

/// The whole mission dragged out of the app, onto ForeFlight beside it on an iPad (docs/IOS_PLAN.md §3.6). The pack is made only once
/// something takes the drop, with the choices as they were last left, so a drag that is let go of makes nothing and sends no threat to the
/// server.
@MainActor
public enum PackDrag {
    /// `said` is told why there is no pack, or what it had to leave out: the drop itself has nowhere to say it.
    public static func provider(
        _ workspace: ForeFlightWorkspace, name: String, said: @escaping @MainActor @Sendable (String) -> Void
    ) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerFileRepresentation(for: .zip, visibility: .all) { completion in
            let done = Done(call: completion)
            let progress = Progress(totalUnitCount: 1)
            let work = Task { @MainActor in
                let file = await workspace.send(name: name)
                guard let file, let url = SharedFiles.write(file) else {
                    said(workspace.error ?? "The content pack could not be made.")
                    return done.call(nil, false, CocoaError(.fileWriteUnknown))
                }
                progress.completedUnitCount = 1
                done.call(url, false, nil)
                if let leftOut = workspace.leftOut { said(leftOut) }
            }
            progress.cancellationHandler = { work.cancel() }
            return progress
        }
        return provider
    }

    /// The provider's own callback, which may be called from any thread.
    private struct Done: @unchecked Sendable {
        let call: (URL?, Bool, (any Error)?) -> Void
    }
}
