import CoreDocuments
import UIKit

/// The LZ card as a page, drawn on the device: the workbook's own layout (`backend/lz_template.xlsx`: its cells, words, colours and rows),
/// on US Letter. The places below are the template's, its column and row sizes to scale.
public enum LzCardPdf {
    /// The template's columns A to J in characters, and its rows 1 to 28 in points.
    private static let columns: [CGFloat] = [7.73, 7.73, 11.82, 11.73, 6.54, 6.54, 6.54, 7.73, 7.73, 16.27]
    private static let rows: [CGFloat] =
        [20.5] + [CGFloat](repeating: 18.5, count: 4) + [CGFloat](repeating: 26, count: 16)
        + [CGFloat](repeating: 24, count: 6) + [18.5]
    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let margin: CGFloat = 36

    private static let blue = UIColor(red: 0, green: 0, blue: 1, alpha: 1)
    private static let yellow = UIColor(red: 1, green: 1, blue: 0x99 / 255, alpha: 1)

    private enum Place { case left, middle, right }

    /// The page of `form` round a picture as `CardCapture` drew it; nil when the picture cannot be read.
    public static func draw(_ form: LzCardForm, jpeg: Data) -> Data? { UIImage(data: jpeg).map { draw(form, picture: $0) } }

    static func draw(_ form: LzCardForm, picture: UIImage) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: "\(form.label) \(form.name)", kCGPDFContextCreator as String: "EZ/PZ"]
        return UIGraphicsPDFRenderer(bounds: page, format: format).pdfData { context in
            context.beginPage()
            // A page with no colour of its own is drawn on black by some viewers.
            UIColor.white.setFill()
            context.fill(page)
            let sheet = Sheet()
            // The head: the kind and the name in white on blue, and the north arrow's corner.
            sheet.cell("A1", "I1", fill: blue, border: 1.5)
            sheet.words(form.label, "A1", "A1", size: 16, bold: true, color: .white, place: .left)
            sheet.words(form.name, "B1", "I1", size: 16, bold: true, color: .white, place: .middle)
            sheet.cell("J1", "J5", border: 1.5)
            north(sheet.rect("J1", "J5"))
            for (row, name, value) in [
                (2, "OBJECTIVE:", form.objective), (3, "MGRS GRID:", form.mgrs), (4, "LAT LONG:", form.latLong),
                (5, "ELEV:", form.elevation),
            ] {
                sheet.cell("A\(row)", "I\(row)")
                sheet.words(name, "A\(row)", "C\(row)", size: 11, bold: true, place: .left)
                sheet.words(value, "D\(row)", "I\(row)", size: 11, place: .middle)
            }
            // The picture keeps its shape in the space the template gives it.
            let space = sheet.rect("A6", "J21")
            let fit = min(space.width / picture.size.width, space.height / picture.size.height)
            let size = CGSize(width: picture.size.width * fit, height: picture.size.height * fit)
            picture.draw(
                in: CGRect(x: space.midX - size.width / 2, y: space.midY - size.height / 2, width: size.width, height: size.height))
            sheet.cell("A6", "J21", border: 1.5)
            for (from, to, name) in [
                ("A22", "B22", "CALL SIGN"), ("C22", "C22", "FREQ"), ("D22", "D22", "FORMATION"), ("E22", "G22", "LAND DIR"),
                ("H22", "I22", "GO AROUND"), ("J22", "J22", "T/O DIR"),
            ] {
                sheet.cell(from, to, fill: yellow)
                sheet.words(name, from, to, size: 12, bold: true, place: .middle)
            }
            for (from, to, value) in [
                ("A23", "B24", form.callSign), ("C23", "C24", form.freq), ("D23", "D24", form.landing), ("E23", "G23", form.landDir),
                ("H23", "I25", form.goAround), ("J23", "J23", form.takeoffDir), ("J25", "J25", form.takeoff),
            ] {
                sheet.cell(from, to)
                sheet.words(value, from, to, size: 11, place: .middle)
            }
            sheet.cell("E24", "G24")
            sheet.words("DOOR:", "E24", "E24", size: 9, bold: true, place: .right)
            sheet.words(form.door, "F24", "G24", size: 11, place: .middle)
            sheet.cell("J24", "J24")
            sheet.words("FORMATION:", "J24", "J24", size: 9, bold: true, place: .middle)
            sheet.cell("A25", "D25")
            sheet.words("WEAPONS STATUS:", "A25", "B25", size: 8, bold: true, place: .left)
            sheet.words(form.weapons, "C25", "D25", size: 11, place: .left)
            sheet.cell("E25", "G25")
            sheet.words("LOAD:", "E25", "E25", size: 9, bold: true, place: .right)
            sheet.words(form.load, "F25", "G25", size: 11, place: .middle)
            sheet.cell("A26", "J27", border: 1.5)
            sheet.paragraph(form.remarks, "A26", "J27", size: 11)
            sheet.cell("A28", "G28", fill: blue, border: 1.5)
            sheet.words(form.label, "A28", "A28", size: 11, bold: true, color: .white, place: .left)
            sheet.words(form.name, "B28", "G28", size: 11, bold: true, color: .white, place: .middle)
            sheet.cell("H28", "J28", border: 1.5)
            sheet.words("Page", "H28", "I28", size: 11, bold: true, place: .left)
        }
    }

    /// The picture is drawn north up: an arrow under its letter.
    private static func north(_ box: CGRect) {
        let letter = NSAttributedString(string: "N", attributes: [.font: font(20, true), .foregroundColor: UIColor.black])
        let size = letter.size()
        letter.draw(at: CGPoint(x: box.midX - size.width / 2, y: box.minY + 6))
        let path = UIBezierPath()
        let top = box.minY + 10 + size.height
        path.move(to: CGPoint(x: box.midX, y: top))
        path.addLine(to: CGPoint(x: box.midX + 9, y: box.maxY - 10))
        path.addLine(to: CGPoint(x: box.midX, y: box.maxY - 18))
        path.addLine(to: CGPoint(x: box.midX - 9, y: box.maxY - 10))
        path.close()
        UIColor.black.setFill()
        path.fill()
    }

    private static func font(_ size: CGFloat, _ bold: Bool) -> UIFont {
        UIFont(name: bold ? "Arial-BoldMT" : "ArialMT", size: size) ?? .systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    /// The template's grid on the page, read by its cells' names.
    private struct Sheet {
        let scale: CGFloat
        let origin: CGPoint
        private let x: [CGFloat]
        private let y: [CGFloat]

        init() {
            // A column of n characters is 7n + 5 pixels, at 96 to the inch.
            let wide = LzCardPdf.columns.map { (7 * $0 + 5) * 0.75 }
            let room = LzCardPdf.page.insetBy(dx: LzCardPdf.margin, dy: LzCardPdf.margin)
            let width = wide.reduce(0, +)
            let height = LzCardPdf.rows.reduce(0, +)
            scale = min(room.width / width, room.height / height)
            origin = CGPoint(x: room.midX - width * scale / 2, y: room.minY)
            x = wide.reduce(into: [0]) { $0.append($0.last! + $1) }
            y = LzCardPdf.rows.reduce(into: [0]) { $0.append($0.last! + $1) }
        }

        func rect(_ from: String, _ to: String) -> CGRect {
            func at(_ cell: String) -> (Int, Int) { (Int(cell.unicodeScalars.first!.value) - 65, Int(cell.dropFirst())! - 1) }
            let (c0, r0) = at(from)
            let (c1, r1) = at(to)
            return CGRect(
                x: origin.x + x[c0] * scale, y: origin.y + y[r0] * scale, width: (x[c1 + 1] - x[c0]) * scale,
                height: (y[r1 + 1] - y[r0]) * scale)
        }

        func cell(_ from: String, _ to: String, fill: UIColor? = nil, border: CGFloat = 0.6) {
            let path = UIBezierPath(rect: rect(from, to))
            if let fill {
                fill.setFill()
                path.fill()
            }
            UIColor.black.setStroke()
            path.lineWidth = border
            path.stroke()
        }

        /// One line, made smaller until it fits its cell: a card never shows half a frequency.
        func words(
            _ text: String, _ from: String, _ to: String, size: CGFloat, bold: Bool = false, color: UIColor = .black, place: Place
        ) {
            guard !text.isEmpty else { return }
            let box = rect(from, to).insetBy(dx: 3, dy: 1)
            var points = size * scale
            func made(_ p: CGFloat) -> NSAttributedString {
                NSAttributedString(string: text, attributes: [.font: LzCardPdf.font(p, bold), .foregroundColor: color])
            }
            while points > 4, made(points).size().width > box.width { points -= 0.5 }
            let line = made(points)
            let measured = line.size()
            let left =
                switch place {
                case .left: box.minX
                case .middle: box.midX - measured.width / 2
                case .right: box.maxX - measured.width
                }
            line.draw(at: CGPoint(x: left, y: box.midY - measured.height / 2))
        }

        /// The remarks, wrapped, and made smaller until they all fit; what still does not at 5 points runs out of the box and is cut there.
        func paragraph(_ text: String, _ from: String, _ to: String, size: CGFloat) {
            let box = rect(from, to).insetBy(dx: 4, dy: 3)
            var points = size * scale
            func made(_ p: CGFloat) -> NSAttributedString {
                NSAttributedString(string: text, attributes: [.font: LzCardPdf.font(p, false)])
            }
            func height(_ p: CGFloat) -> CGFloat {
                made(p).boundingRect(
                    with: CGSize(width: box.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil
                ).height
            }
            while points > 5, height(points) > box.height { points -= 0.5 }
            made(points).draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
    }
}
