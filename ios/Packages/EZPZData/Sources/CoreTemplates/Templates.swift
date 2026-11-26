import Foundation

/// The files the app builds exports on, bundled: the web's AMPS mission (`frontend/public/msnx_template.msnx`, the one UH-60L vehicle
/// model the app can make a mission for). A copy held byte for byte to the web's by `TemplatesTests`, as Android copies it at build.
public enum Templates {
    /// The AMPS mission an export is built on, or nil if the bundle lacks it (a broken build).
    public static func mission() -> Data? {
        Bundle.module.url(forResource: "msnx_template", withExtension: "msnx", subdirectory: "Templates").flatMap {
            try? Data(contentsOf: $0)
        }
    }
}
