import Foundation
import SlateSyncDomain

/// A second reading carries identities only. It cannot supply or replace a
/// Scene, Shot, Take, status or note in the original transcription.
struct VerticalCameraInventory {
    private struct Reading: Decodable {
        let sourceCell: String?
        let videoCode: String?
        let explicitRoll: String?
    }
    private struct Wire: Decodable {
        let cameraRolls: [String: [String]]
        let cells: [Reading]
    }
    private struct Entry {
        let slot: Int
        let code: String
        let reel: String?
    }

    private let entries: [Entry]

    init(text: String, groups: Int) throws {
        let cleaned = JSONTextRepair.repair(text).text
        let raw = try JSONDecoder().decode(Wire.self, from: Data(cleaned.utf8))
        // The literal C011 identifies camera C, even if transcribed in the A
        // header bucket. Never infer a missing camera letter from the digits.
        let literals = Set(["A","B","C","D"].flatMap { raw.cameraRolls[$0] ?? [] }.compactMap { raw -> String? in
            let reel = ResolveCSVNormalization.clean(raw).uppercased()
            return reel.wholeMatch(of: /[A-D][0-9]{1,4}/) != nil ? reel : nil
        })
        let headers = Dictionary(grouping: literals, by: { String($0.prefix(1)) })
        var readings: [Entry] = []
        for cell in raw.cells {
            let address = ResolveCSVNormalization.clean(cell.sourceCell).uppercased()
            guard let m = address.wholeMatch(of: /([1-9][0-9]?)([A-D])/), let row = Int(m.1), row <= groups,
                  let camera = m.2.utf8.first else { continue }
            let options = headers[String(m.2)] ?? []
            let explicit = ResolveCSVNormalization.clean(cell.explicitRoll).uppercased()
            let reel: String?
            if options.count == 1 { reel = options.first }
            else { reel = options.contains(explicit) ? explicit : nil }
            // A reader can repeat the printed camera letter in the code
            // (A015 in cell 5A). Only join its ordinal to a main reading;
            // an unrelated prefix or an invented new video is never accepted.
            let video = ResolveCSVNormalization.clean(cell.videoCode).uppercased()
            // Reprinting C0 before an already padded suffix can yield C0014.
            // Compare numeric ordinals, retaining the production C000–C099 limit.
            guard let parsed = video.wholeMatch(of: /([A-D]?)([0-9]{1,6})(?:\s*[-–—至]\s*([A-D]?)([0-9]{1,6}))?/),
                  [Substring(""), "C", m.2].contains(parsed.1),
                  [Substring(""), "C", m.2].contains(parsed.3 ?? ""),
                  let first = Int(parsed.2), let last = Int(parsed.4 ?? parsed.2),
                  first <= last, last < 100 else { continue }
            for ordinal in first...last {
                readings.append(.init(slot: (row - 1) * 4 + Int(camera - 65),
                                      code: String(format: "C%03d", ordinal), reel: reel))
            }
        }
        // Repeated readings of the very same cell/code do not create footage.
        // Conflicting reel declarations for that cell stay unresolved.
        let bySlot = Dictionary(grouping: readings, by: \.slot)
        entries = bySlot.keys.sorted().flatMap { slot in
            let byCode = Dictionary(grouping: bySlot[slot] ?? [], by: \.code)
            return byCode.keys.sorted().map { code in
                let values = Set((byCode[code] ?? []).map(\.reel))
                return Entry(slot: slot, code: code, reel: values.count == 1 ? values.first ?? nil : nil)
            }
        }
    }

    /// Unique clip ordinals can be joined without relying on response order.
    /// For reused ordinals, unique clips on both sides delimit unambiguous
    /// intervals. Adjacent equal ordinals in different cameras are never
    /// assigned by response order or by eliminating a remaining candidate.
    func bindings(for records: [RecognitionRecord]) -> [String?] {
        let source = records.map { $0.videoCode ?? "" }
        let index = entries.map(\.code)
        let sourceGroups = Dictionary(grouping: source.indices, by: { source[$0] })
        let indexGroups = Dictionary(grouping: index.indices, by: { index[$0] })
        let unique = Set(sourceGroups.keys.filter { sourceGroups[$0]?.count == 1 && indexGroups[$0]?.count == 1 })
        let sameAnchorOrder = source.filter(unique.contains) == index.filter(unique.contains)
        func intervals(_ codes: [String]) -> [Int] {
            var interval = 0
            return codes.map { code in
                if unique.contains(code) { interval += 1 }
                return interval
            }
        }
        let sourceIntervals = intervals(source), indexIntervals = intervals(index)
        return source.indices.map { i in
            let code = source[i]
            guard let candidates = indexGroups[code] else { return nil }
            if unique.contains(code) { return entries[candidates[0]].reel }
            guard sameAnchorOrder, !unique.isEmpty || candidates.count == sourceGroups[code]?.count else { return nil }
            let sources = (sourceGroups[code] ?? []).filter { sourceIntervals[$0] == sourceIntervals[i] }
            let targets = candidates.filter { indexIntervals[$0] == sourceIntervals[i] }
            guard sources.count == targets.count, !targets.isEmpty else { return nil }
            let reels = Set(targets.map { entries[$0].reel })
            if reels.count == 1 { return reels.first ?? nil }
            // A multi-camera take can use the same clip ordinal on both reels.
            // Confirm an already complete bijection within that physical group;
            // never swap a record's identity or infer one from a leftover reel.
            let originals = sources.map { records[$0].cardNumber }
            if !reels.contains(nil), reels.count == targets.count, Set(originals) == reels,
               Set(targets.map { entries[$0].slot / 4 }).count == 1,
               sources.allSatisfy({ records[$0].scene == records[i].scene && records[$0].shot == records[i].shot
                                    && records[$0].take == records[i].take }) {
                return records[i].cardNumber
            }
            return nil
        }
    }

    static let system = "你只负责核验纵向场记单的素材身份。先独立读取页顶手写卷号，再按原印机位读取有手写尾数的视频码。只输出 JSON。卷号的首位为摄影机字母，后跟卷号数字，必须保留字母；不要把靠近表格边线的手写卷号当成页码。"

    static func instruction(_ ink: [String]) -> String {
        let cameras = Set(ink.compactMap(\.last)).sorted().map(String.init)
        let header = #"索引图顶部是放大的页顶登记，下面每格保留原印机位和视频码。依序转录手写号码，范围逐条展开并共用 sourceCell。只看得到预印 C0 的格跳过。请按 {"cameraRolls":{"A":[],"B":[],"C":[],"D":[]},"cells":[{"sourceCell":"格号","videoCode":"C加三位数字","explicitRoll":null}]} 返回结果。每个机位数组只填写看到的完整卷号。同机有多个卷而且格内有明确换卷依据时才填写 explicitRoll。"#
        guard !ink.isEmpty else { return header }
        return header + " 本地像素检查标出的有墨迹子行：" + ink.joined(separator: "、") + "。请尤其核对 " + cameras.joined(separator: "、") + " 机的页顶登记，图像不明确时留空。"
    }

    static let schema: JSONValue = {
        let cameras = ["A","B","C","D"]
        let rolls: JSONValue = .object(["type": .string("array"), "items": .object(["type": .string("string")])])
        func object(_ properties: [String: JSONValue]) -> JSONValue {
            .object(["type": .string("object"), "additionalProperties": .boolean(false),
                     "properties": .object(properties), "required": .array(properties.keys.sorted().map(JSONValue.string))])
        }
        let cell = object(["sourceCell": .object(["type": .string("string")]),
                           "videoCode": .object(["type": .string("string")]),
                           "explicitRoll": .object(["type": .array([.string("string"),.string("null")])])])
        return object(["cameraRolls": object(Dictionary(uniqueKeysWithValues: cameras.map { ($0,rolls) })),
                       "cells": .object(["type": .string("array"), "items": cell])])
    }()
}
