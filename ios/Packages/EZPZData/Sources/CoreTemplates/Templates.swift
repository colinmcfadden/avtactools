import Foundation

/// The files the app builds exports on, bundled: the web's AMPS mission (`frontend/public/msnx_template.msnx`, the one UH-60L vehicle
/// model the app can make a mission for) and the backend's AMPS threat file (`backend/threat_template.ths`, a real one with its data
/// removed). Copies held byte for byte to theirs by `TemplatesTests`, as Android copies them at build.
public enum Templates {
    /// The AMPS mission an export is built on, or nil if the bundle lacks it (a broken build).
    public static func mission() -> Data? {
        bytes("msnx_template", "msnx")
    }

    /// The AMPS threat file an export is built on (`ThsWriter`), or nil if the bundle lacks it.
    public static func threats() -> Data? { bytes("threat_template", "ths") }

    private static func bytes(_ name: String, _ ext: String) -> Data? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Templates").flatMap { try? Data(contentsOf: $0) }
    }
}
