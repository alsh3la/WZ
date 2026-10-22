//
//  R2XML.swift
//  R2Engine
//
//  Small, strict XML reader for S3 responses (ListObjectsV2, ListBuckets,
//  DeleteObjects results, errors). It tracks the element stack, so the request's
//  own top-level <Prefix> can never be confused with <CommonPrefixes><Prefix>,
//  and values are kept verbatim (object keys may start/end with spaces).
//

import Foundation

final class R2XMLParser: NSObject, XMLParserDelegate {

    struct Record {
        let tag: String
        var fields: [String: String]
    }

    private let recordTags: Set<String>
    private(set) var records: [Record] = []
    /// Leaf elements that are direct children of the root (IsTruncated, NextContinuationToken, …).
    private(set) var topLevel: [String: String] = [:]

    private var stack: [String] = []
    private var current: Record?
    private var text = ""

    init(recordTags: Set<String>) {
        self.recordTags = recordTags
    }

    func parse(_ data: Data) throws {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false   // no XXE
        guard parser.parse() else {
            throw R2Error.decoding("XML parse failed: \(parser.parserError?.localizedDescription ?? "unknown error")")
        }
    }

    func records(_ tag: String) -> [Record] { records.filter { $0.tag == tag } }

    // MARK: XMLParserDelegate

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        stack.append(elementName)
        text = ""
        if recordTags.contains(elementName) {
            current = Record(tag: elementName, fields: [:])
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(data: CDATABlock, encoding: .utf8) ?? ""
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        stack.removeLast()
        if recordTags.contains(elementName) {
            if let c = current { records.append(c) }
            current = nil
        } else if current != nil {
            if stack.last == current?.tag { current?.fields[elementName] = text }
        } else if stack.count == 1 {
            topLevel[elementName] = text
        }
        text = ""
    }
}

extension String {
    var r2Trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}