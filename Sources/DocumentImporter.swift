import Foundation
import PDFKit
import UniformTypeIdentifiers
import ZIPFoundation

struct DocumentImporter {
    static var supportedTypes: [UTType] {
        var types: [UTType] = [.plainText, .pdf]
        if let docxType = UTType(filenameExtension: "docx") { types.append(docxType) }
        return types
    }
    static func extractText(from url: URL) throws -> String {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        switch url.pathExtension.lowercased() {
        case "txt", "md": return try parseTXT(url: url)
        case "pdf": return try parsePDF(url: url)
        case "docx": return try parseDOCX(url: url)
        default: throw NSError(domain: "DocumentImporter", code: -1, userInfo: [NSLocalizedDescriptionKey: "不支持的文件格式"])
        }
    }
    private static func parseTXT(url: URL) throws -> String {
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) { return utf8 }
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return try String(contentsOf: url, encoding: gbk)
    }
    private static func parsePDF(url: URL) throws -> String {
        guard let doc = PDFDocument(url: url), let text = doc.string else {
            throw NSError(domain: "DocumentImporter", code: -2, userInfo: [NSLocalizedDescriptionKey: "无法读取 PDF 文字"])
        }
        return text
    }
    private static func parseDOCX(url: URL) throws -> String {
        let archive = try Archive(url: url, accessMode: .read)
        guard let entry = archive["word/document.xml"] else {
            throw NSError(domain: "DocumentImporter", code: -3, userInfo: [NSLocalizedDescriptionKey: "无效 Word 文档"])
        }
        var xmlData = Data()
        _ = try archive.extract(entry) { xmlData.append($0) }
        return DocxXMLParser().parse(data: xmlData)
    }
}

private class DocxXMLParser: NSObject, XMLParserDelegate {
    private var resultText = ""; private var inText = false
    func parse(data: Data) -> String {
        let p = XMLParser(data: data); p.delegate = self; p.parse()
        return resultText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        if elementName == "w:t" { inText = true } else if elementName == "w:br" { resultText += "\n" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if inText { resultText += string } }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "w:t" { inText = false } else if elementName == "w:p" { resultText += "\n" }
    }
}
