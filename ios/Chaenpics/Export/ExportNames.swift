import Foundation

/// 내보낼 파일과 폴더의 이름. 쓸 수 없는 글자를 바꾸고, 같은 폴더에서 겹치면 번호를 붙인다.
struct ExportNames {
    private var taken: Set<String> = []
    private var folderPaths: [Folder.ID: String] = [:]

    /// `directory`는 빈 글자이거나 "여행/2026.10 제주"처럼 이 값이 만든 폴더다.
    mutating func path(for name: String, in directory: String = "") -> String {
        let name = Self.safeName(name)
        let dot = name.lastIndex(of: ".") ?? name.endIndex
        var path = Self.join(directory, name)
        var number = 2
        // 아이폰과 맥은 대소문자만 다른 이름을 같은 파일로 본다.
        while !taken.insert(path.lowercased()).inserted {
            path = Self.join(directory, "\(name[..<dot])_\(number)\(name[dot...])")
            number += 1
        }
        return path
    }

    /// 라이브 포토처럼 이름이 같아야 한 쌍으로 읽히는 두 파일. 겹치면 두 이름에 같은 번호를 붙인다.
    /// `name`의 확장자가 대문자면 짝의 확장자도 대문자로 맞춘다("IMG_4021.HEIC", "IMG_4021.MOV").
    mutating func paths(for name: String, pairedWith pairedExtension: String, in directory: String = "") -> (String, String?) {
        let name = Self.safeName(name)
        let dot = name.lastIndex(of: ".") ?? name.endIndex
        let photoExtension = name[dot...].dropFirst()
        let paired = photoExtension.contains(where: \.isLowercase) || photoExtension.isEmpty
            ? pairedExtension.lowercased() : pairedExtension.uppercased()
        // 확장자까지 같으면 한 이름이 되어 짝을 지을 수 없다.
        guard photoExtension.lowercased() != paired.lowercased() else {
            return (path(for: name, in: directory), path(for: "\(name[..<dot]).\(paired)", in: directory))
        }
        var number = 1
        while true {
            let stem = number == 1 ? String(name[..<dot]) : "\(name[..<dot])_\(number)"
            let first = Self.join(directory, "\(stem)\(name[dot...])")
            let second = Self.join(directory, "\(stem).\(paired)")
            if !taken.contains(first.lowercased()), !taken.contains(second.lowercased()) {
                taken.formUnion([first.lowercased(), second.lowercased()])
                return (first, second)
            }
            number += 1
        }
    }

    /// 맨 위 폴더부터의 경로. 이름을 바꾸다 같아진 폴더끼리 섞이지 않게 폴더마다 경로 하나를 정해 둔다.
    mutating func directory(of folders: [Folder]) -> String {
        folders.reduce("") { parent, folder in
            if let path = folderPaths[folder.id] { return path }
            // 폴더 이름의 점은 확장자가 아니라서 번호가 이름 끝에 붙도록 따로 만든다.
            let name = Self.safeName(folder.name)
            var path = Self.join(parent, name)
            var number = 2
            while !taken.insert(path.lowercased()).inserted {
                path = Self.join(parent, "\(name)_\(number)")
                number += 1
            }
            folderPaths[folder.id] = path
            return path
        }
    }

    /// 이름 하나가 폴더 하나, 파일 하나가 되게 한다. "/"나 ".."이 남으면 다른 폴더에 풀린다.
    static func safeName(_ name: String) -> String {
        let replaced = String(name.precomposedStringWithCanonicalMapping.unicodeScalars.map { scalar -> Character in
            let isUnsafe = "/\\:*?\"<>|".unicodeScalars.contains(scalar)
                || [.control, .format, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
                    // 여러 글자를 하나로 잇는 글자라 빼면 이모지가 쪼개진다.
                    && scalar != "\u{200D}"
            return isUnsafe ? "_" : Character(scalar)
        })
        // 앞의 점은 숨긴 파일이 되고, 끝의 점과 공백은 윈도우가 떼어 버린다.
        let start = replaced.drop { $0 == "." || $0.isWhitespace }
        let end = start.lastIndex { $0 != "." && !$0.isWhitespace }
        let trimmed = end.map { String(start[...$0]) } ?? ""
        return trimmed.isEmpty ? unnamed : shortened(trimmed)
    }

    private static let unnamed = "이름 없음"

    /// 파일 시스템이 받는 255바이트에서 겹칠 때 붙일 번호 몫을 남긴다. 한글 100자 폴더 이름은 300바이트다.
    private static func shortened(_ name: String) -> String {
        let maxBytes = 240
        guard name.utf8.count > maxBytes else { return name }
        // 긴 글이 점으로 이어진 것은 확장자가 아니다.
        let fileExtension = name.lastIndex(of: ".").map { name[$0...] }.flatMap { $0.utf8.count <= 16 ? $0 : nil } ?? ""
        var stem = name.dropLast(fileExtension.count)
        // 잘린 끝에 점이나 공백이 드러나면 그것도 뗀다.
        while let last = stem.last, stem.utf8.count + fileExtension.utf8.count > maxBytes || last == "." || last.isWhitespace {
            stem.removeLast()
        }
        // 한 글자에 기호를 수백 개 붙이면 그 글자만으로 넘친다. 빈 이름은 폴더 단계를 없애고 확장자만 있는 숨긴 파일을 만든다.
        return (stem.isEmpty ? unnamed : String(stem)) + fileExtension
    }

    private static func join(_ directory: String, _ name: String) -> String {
        directory.isEmpty ? name : "\(directory)/\(name)"
    }
}
