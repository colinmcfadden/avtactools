import CoreTemplates
import CoreTesting
import Testing

@Suite struct TemplatesTests {
    /// The bundled copy is the web's file, byte for byte: change the web's, then copy it here.
    @Test func theMissionTemplateIsTheWebs() throws {
        #expect(Templates.mission() == (try Fixtures.repositoryBytes("frontend/public/msnx_template.msnx")))
    }

    @Test func theThreatTemplateIsTheBackends() throws {
        #expect(Templates.threats() == (try Fixtures.repositoryBytes("backend/threat_template.ths")))
    }
}
