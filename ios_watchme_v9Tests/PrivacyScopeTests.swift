import Foundation
import Testing
@testable import ios_watchme_v9

struct PrivacyScopeTests {
    @Test func legacyFieldsAreNotReencoded() throws {
        let old = Data(#"{"subject_id":"example","name":"A","notes":"private","prefecture":"x","city":"y","cognitive_type":"z","diagnosis":"private"}"#.utf8)
        let subject = try JSONDecoder().decode(Subject.self, from: old)
        let data = try JSONEncoder().encode(subject.withAvatarUrl("example"))
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(fields.keys) == ["subject_id", "name", "avatar_url"])
    }

    @Test func profilePatchLeavesLegacyFieldsUntouched() throws {
        let update = SubjectProfileUpdate(name: "A", age: nil, gender: nil, updated_at: "test")
        let data = try JSONEncoder().encode(update)
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(fields.keys) == ["name", "age", "gender", "updated_at"])
        #expect(fields["gender"] is NSNull)
    }
}
