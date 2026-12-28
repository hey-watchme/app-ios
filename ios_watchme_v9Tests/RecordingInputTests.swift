import Foundation
import Testing
@testable import ios_watchme_v9

struct RecordingInputTests {
    @Test func finalizedRecording() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        func duration(_ data: Data, tail: Bool = false) throws -> Double {
            try data.write(to: url)
            return try WAVFile.checkedDuration(of: url, continuation: tail)
        }
        for count in [0, 3200, 32000] {
            let file = WAVFile.header(dataSize: UInt32(count)) + Data(count: count)
            #expect(throws: WAVFile.RepairError.tooShort) { try duration(file) }
            if count > 0 { #expect(try duration(file, tail: true) > 0) }
        }
        var padded = WAVFile.header(dataSize: 0)
        padded.replaceSubrange(4..<8, with: [248, 15, 0, 0])
        padded.insert(contentsOf: Array("FLLR".utf8) + [204, 15, 0, 0] + [UInt8](repeating: 0, count: 4044), at: 36)
        #expect(padded.count == 4096)
        #expect(throws: WAVFile.RepairError.tooShort) { try duration(padded) }
        #expect(throws: WAVFile.RepairError.notRIFF) { try duration(Data(count: 40000)) }
        #expect(throws: WAVFile.RepairError.notRIFF) { try duration(WAVFile.header(dataSize: 40000)) }
        for count in [32002, 9600000] {
            #expect(try duration(WAVFile.header(dataSize: UInt32(count)) + Data(count: count)) == Double(count) / 32000)
        }
    }
}
