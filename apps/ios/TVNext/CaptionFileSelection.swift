import Foundation

/// Ranks the caller's eligible subtitle files the way FongMi LocalSubtitleScanner does.
enum CaptionFileSelection {
    static func candidates<File>(for mediaName: String, in files: [File],
                                 filename: (File) -> String) -> [File] {
        func stem(_ name: String) -> String {
            guard let dot = name.lastIndex(of: ".") else { return name.lowercased() }
            return name[..<dot].lowercased()
        }
        let media = stem(mediaName)
        let ranked = files.map { file in
            let name = filename(file)
            let subtitle = stem(name)
            let exact = subtitle == media
            let matches = exact || subtitle.hasPrefix(media + ".")
            return (file: file, name: name, exact: exact, matches: matches)
        }
        let matches = ranked.filter { $0.matches }
        return (matches.isEmpty ? ranked : matches).sorted { lhs, rhs in
            if lhs.exact != rhs.exact { return lhs.exact }
            let order = lhs.name.caseInsensitiveCompare(rhs.name)
            return order == .orderedSame ? lhs.name < rhs.name : order == .orderedAscending
        }.map { $0.file }
    }
}

struct LocalPlaybackFiles {
    let media: URL
    let captions: [URL]

    init(_ urls: [URL]) throws {
        let mediaFiles = urls.filter(LocalMediaStager.supports)
        guard let first = mediaFiles.first else { throw LocalMediaError.unsupportedFormat }
        guard mediaFiles.count == 1 else { throw SelectionError.multipleMedia }
        let subtitles = urls.filter(LocalCaptionReader.supports)
        guard urls.count == 1 + subtitles.count else { throw SelectionError.unsupportedSidecar }
        media = first
        captions = CaptionFileSelection.candidates(for: first.lastPathComponent, in: subtitles,
                                                   filename: \.lastPathComponent)
    }

    private enum SelectionError: LocalizedError {
        case multipleMedia, unsupportedSidecar
        var errorDescription: String? {
            switch self {
            case .multipleMedia: return "一次只能打开一个媒体文件，可同时选择多份字幕。"
            case .unsupportedSidecar: return "随片文件仅支持 SRT、VTT、ASS、SSA 和 TTML 字幕。"
            }
        }
    }
}

/// An in-memory snapshot of one explicitly selected directory. Never recurses,
/// opens a listed file, or rebuilds a security-scoped child URL from its path.
struct LocalMediaFolder: Sendable {
    // Keep the original picker grant; the coordinator may supply a different URL.
    let directory: URL
    let media: [URL]
    private let captions: [URL]

    func selection(for url: URL) throws -> LocalPlaybackFiles {
        guard media.contains(url) else { throw FolderError.unavailable }
        return try LocalPlaybackFiles([url] + captions)
    }

    static func load(_ folder: URL) async throws -> LocalMediaFolder {
        try Task<Never, Never>.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            guard folder.isFileURL else { throw FolderError.unavailable }
            #if canImport(Darwin)
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            var failure: NSError?
            var result: Result<LocalMediaFolder, Error>?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: folder, options: .withoutChanges,
                                                             error: &failure) { accessible in
                result = Result { try scan(accessible, grant: folder) }
            }
            if let failure { throw failure }
            guard let result else { throw FolderError.unavailable }
            return try result.get()
            #else
            return try scan(folder, grant: folder)
            #endif
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private static func scan(_ folder: URL, grant: URL) throws -> LocalMediaFolder {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        let root = try folder.resourceValues(forKeys: keys)
        guard root.isDirectory == true, root.isSymbolicLink == false else { throw FolderError.unavailable }
        var enumerationFailed = false
        guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in enumerationFailed = true; return false }) else { throw FolderError.unavailable }
        var media: [URL] = []
        var captions: [URL] = []
        var count = 0
        for case let child as URL in items {
            try Task<Never, Never>.checkCancellation()
            count += 1
            guard count <= 512 else { throw FolderError.tooManyItems }
            guard LocalMediaStager.supports(child) || LocalCaptionReader.supports(child) else { continue }
            let values = try child.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink == false else { continue }
            if LocalMediaStager.supports(child) { media.append(child) }
            else { captions.append(child) }
        }
        guard !enumerationFailed else { throw FolderError.unavailable }
        guard !media.isEmpty else { throw LocalMediaError.unsupportedFormat }
        return LocalMediaFolder(directory: grant, media: media.sorted {
            let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return order == .orderedSame ? $0.lastPathComponent < $1.lastPathComponent : order == .orderedAscending
        }, captions: captions)
    }

    private enum FolderError: LocalizedError {
        case unavailable, tooManyItems
        var errorDescription: String? {
            switch self {
            case .unavailable: return "无法读取选择的文件夹。"
            case .tooManyItems: return "文件夹项目超过 512 个，请选择较小的文件夹或直接选择媒体。"
            }
        }
    }
}
