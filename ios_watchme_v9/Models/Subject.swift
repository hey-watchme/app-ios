//
//  Subject.swift
//  ios_watchme_v9
//
//  Created by Claude on 2025/07/28.
//

import Foundation

// MARK: - Subject Model
struct Subject: Codable, Equatable {
    let subjectId: String
    let name: String?
    let age: Int?
    let gender: String?
    let avatarUrl: String?
    let createdByUserId: String?
    let createdAt: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case subjectId = "subject_id"
        case name
        case age
        case gender
        case avatarUrl = "avatar_url"
        case createdByUserId = "created_by_user_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
    
    /// Same subject with a new avatar URL (used to update every screen right after upload).
    func withAvatarUrl(_ url: String) -> Subject {
        Subject(
            subjectId: subjectId, name: name, age: age, gender: gender, avatarUrl: url,
            createdByUserId: createdByUserId, createdAt: createdAt, updatedAt: updatedAt
        )
    }

    // 年齢と性別を組み合わせた表示文字列
    var ageGenderDisplay: String? {
        var parts: [String] = []
        
        if let age = age {
            parts.append("\(age)歳")
        }
        
        if let gender = gender {
            parts.append(gender)
        }
        
        return parts.isEmpty ? nil : parts.joined(separator:"・")
    }
    
    // 分析対象の情報が設定されているかどうか
    var hasMetadata: Bool {
        return name != nil || age != nil || gender != nil
    }
}

/// Only writable basic fields. Hidden legacy fields must never be overwritten, even with null.
struct SubjectProfileUpdate: Encodable {
    let name: String
    let age: Int?
    let gender: String?
    let updated_at: String

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(age, forKey: .age)
        try container.encode(gender, forKey: .gender)
        try container.encode(updated_at, forKey: .updated_at)
    }

    enum CodingKeys: String, CodingKey {
        case name
        case age
        case gender
        case updated_at
    }
}
