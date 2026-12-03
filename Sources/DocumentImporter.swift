import Foundation
import PDFKit
import UniformTypeIdentifiers
import ZIPFoundation

struct DocumentImporter {
    
    /// 允许导入的文件类型（供 SwiftUI fileImporter 使用）
    static var supportedTypes: [UTType] {
        var types: [UTType] = [.plainText, .pdf]
        if let docxType = UTType(filenameExtension: "docx") {
            types.append(docxType)
        }
        return types
    }
    
    /// 统一提取入口
    static func extractText(from url: URL) throws -> String {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }
        
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "txt", "md":
            return try parseTXT(url: url)
        case "pdf":
            return try parsePDF(url: url)
        case "docx":
            return try parseDOCX(url: url)
        default:
            throw NSError(domain: "DocumentImporter", code: -1, userInfo: [NSLocalizedDescriptionKey: "不支持的文件格式: .\(ext)"])
        }
    }
    
    // MARK: - 解析 TXT（兼容 UTF-8 与中文 GBK 编码）
    private static func parseTXT(url: URL) throws -> String {
        if let utf8Text = try? String(contentsOf: url, encoding: .utf8) {
            return utf8Text
        }
        let gbkEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return try String(contentsOf: url, encoding: gbkEncoding)
    }
    
    // MARK: - 解析 PDF（使用系统原生 PDFKit）
    private static func parsePDF(url: URL) throws -> String {
        guard let pdfDocument = PDFDocument(url: url),
              let text = pdfDocument.string else {
            throw NSError(domain: "DocumentImporter", code: -2, userInfo: [NSLocalizedDescriptionKey: "无法读取该 PDF 的文字内容（可能为纯图片扫描件）"])
        }
        return text
    }
    
    // MARK: - 解析 Word (.docx)
    private static func parseDOCX(url: URL) throws -> String {
        let archive = try Archive(url: url, accessMode: .read)
        guard let entry = archive["word/document.xml"] else {
            throw NSError(domain: "DocumentImporter", code: -3, userInfo: [NSLocalizedDescriptionKey: "无效的 Word 文档结构"])
        }
        
        var xmlData = Data()
        _ = try archive.extract(entry) { data in
            xmlData.append(data)
        }
        
        let parser = DocxXMLParser()
        return parser.parse(data: xmlData)
    }
}

// MARK: - 轻量级 Word XML 文本提取器
private class DocxXMLParser: NSObject, XMLParserDelegate {
    private var resultText = ""
    private var isInsideTextTag = false
    
    func parse(data: Data) -> String {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return resultText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        if elementName == "w:t" {
            isInsideTextTag = true
        } else if elementName == "w:br" {
            resultText += "\n"
        }
    }
    
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if isInsideTextTag {
            resultText += string
        }
    }
    
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "w:t" {
            isInsideTextTag = false
        } else if elementName == "w:p" {
            resultText += "\n"
        }
    }
}
