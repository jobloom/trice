import Foundation
import Testing
@testable import TriceCore

@Suite struct SegmentTests {
    private let job = UUID()

    @Test func streamsAreSplitIntoContiguousRanges() {
        let segments = Segment.plan(job: job, role: .video, length: 25, segmentSize: 10)
        #expect(segments.map(\.range) == [0...9, 10...19, 20...24])
        #expect(segments.map(\.index) == [0, 1, 2])
        #expect(segments.map(\.fileName) == ["video-000000.part", "video-000001.part", "video-000002.part"])
        #expect(Segment.plan(job: job, role: .audio, length: 20, segmentSize: 10).map(\.range) == [0...9, 10...19])
        #expect(Segment.plan(job: job, role: .single, length: 0, segmentSize: 10).isEmpty)
        // A 2 GB stream in 10 MB segments.
        let large = Segment.plan(job: job, role: .video, length: 2_147_483_648, segmentSize: 10 * 1024 * 1024)
        #expect(large.count == 205 && large.last?.range.upperBound == 2_147_483_647)
    }

    @Test func aTaskFindsItsWayBackToItsDownloadAfterARelaunch() throws {
        let segment = Segment(job: job, role: .audio, index: 7, range: 70...79)
        let restored = try #require(Segment(taskDescription: segment.taskDescription))
        #expect(restored == segment)
        for broken in ["", "x/audio/1/0-9", "\(job.uuidString)/audio/1/0-9", "\(job.uuidString.lowercased())/../1/0-9",
                       "\(job.uuidString.lowercased())/audio/-1/0-9", "\(job.uuidString.lowercased())/audio/1/9-0",
                       "\(job.uuidString.lowercased())/audio/1/0-9/extra"] {
            #expect(Segment(taskDescription: broken) == nil, "\(broken)")
        }
    }

    @Test func contentRangeHeaders() {
        #expect(SegmentDownloader.contentRange("bytes 100-199/1000") == 100...199)
        #expect(SegmentDownloader.contentRange("Bytes 0-0/*") == 0...0)
        #expect(SegmentDownloader.contentRange("bytes */1000") == nil)
        #expect(SegmentDownloader.contentRange("bytes 9-1/10") == nil)
        #expect(SegmentDownloader.contentRange("items 0-1/2") == nil)
    }
}
