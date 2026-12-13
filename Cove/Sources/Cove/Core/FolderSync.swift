import Foundation
import SwiftData

extension ConfigBackup {
    /// Manual imports combine collections without treating missing records as deletions.
    @MainActor func mergeImport(into context: ModelContext) throws {
        try validate()
        let local = try ConfigBackup.captureAll(context: context)
        var incoming = self
        let siteIDs = Dictionary(local.sites.compactMap { site -> ([String], UUID)? in
            guard let definition = site.definitionID, let entry = site.entryID else { return nil }
            return ([definition, entry], site.id)
        }, uniquingKeysWith: { first, _ in first })
        for index in incoming.sites.indices {
            let site = incoming.sites[index]
            if let definition = site.definitionID, let entry = site.entryID, let id = siteIDs[[definition, entry]] {
                incoming.sites[index].id = id
            }
        }
        if let favorites {
            let byURL = Dictionary((local.favorites ?? []).map { ($0.pageURL, $0) }, uniquingKeysWith: { first, _ in first })
            incoming.favorites = favorites.map { favorite in
                guard let saved = byURL[favorite.pageURL] else { return favorite }
                var winner = (favorite.addedAt ?? .distantPast) > (saved.addedAt ?? .distantPast) ? favorite : saved
                winner.id = saved.id
                if winner.isArticle == true { winner.articleSnapshot = winner.articleSnapshot ?? favorite.articleSnapshot ?? saved.articleSnapshot }
                return winner
            }
        }
        if let histories {
            let existing = local.histories ?? []
            let byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
            let byResource = Dictionary(existing.compactMap { item in item.resourceKey.map { ($0, item) } },
                                        uniquingKeysWith: { $0.lastReadAt > $1.lastReadAt ? $0 : $1 })
            incoming.histories = histories.map { record in
                guard let match = byID[record.id] ?? record.resourceKey.flatMap({ byResource[$0] }) else { return record }
                var winner = record.lastReadAt > match.lastReadAt ? record : match
                winner.id = match.id
                return winner
            }
        }
        let merged = try FolderSyncMerge.merge(local: local.json(), remote: incoming.json(), baseline: nil)
        try ConfigBackup.decode(merged.data).applySynchronized(to: context)
    }
}

private extension HistoryBackup {
    var resourceKey: [String]? {
        if let url { return [fileType.rawValue, "url", url] }
        if let filePath { return [fileType.rawValue, nasConfigID ?? "", filePath] }
        return nil
    }
}
