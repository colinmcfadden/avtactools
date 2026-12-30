import CoreJS
import CoreMissionPacks
import CoreSync
import Foundation
import GRDB

/// The app's SQLite database, through GRDB: the saved records, the outbox, the sync cursor and the files, in tables of the same
/// names, columns and types as Android's Room database (`android/core-data/schemas/.../5.json`), so the two stores are one design.
/// `SchemaTests` holds them to Room's own SQL.
public final class AppDatabase: Sendable {
    let writer: any DatabaseWriter

    /// A database at `path` (in Application Support, excluded from backup), or in memory for tests.
    public init(path: String? = nil) throws {
        var config = Configuration()
        config.foreignKeysEnabled = true
        if let path {
            writer = try DatabasePool(path: path, configuration: config)
        } else {
            writer = try DatabaseQueue(configuration: config)
        }
        try Self.migrator.migrate(writer)
    }

    /// Room's `createSql`, word for word, with its table names put in.
    static let tables = [
        "CREATE TABLE IF NOT EXISTS `record` (`kind` TEXT NOT NULL, `uuid` TEXT NOT NULL, `serverId` INTEGER, `baseRevision` INTEGER, `name` TEXT NOT NULL, `data` TEXT NOT NULL, `dirty` INTEGER NOT NULL, `deleted` INTEGER NOT NULL, `localVersion` INTEGER NOT NULL, `conflictOf` TEXT, `fileId` TEXT, `fileName` TEXT, `updatedAt` TEXT, PRIMARY KEY(`kind`, `uuid`))",
        "CREATE INDEX IF NOT EXISTS `index_record_kind_deleted` ON `record` (`kind`, `deleted`)",
        "CREATE TABLE IF NOT EXISTS `outbox` (`seq` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `kind` TEXT NOT NULL, `uuid` TEXT NOT NULL, `operation` TEXT NOT NULL, `sentKey` TEXT, `sentVersion` INTEGER, `sentBaseRevision` INTEGER, `sentName` TEXT, `sentData` TEXT, `sentFileId` TEXT, `sentFileName` TEXT, `attempts` INTEGER NOT NULL, `lastError` TEXT, `blocked` INTEGER NOT NULL)",
        "CREATE UNIQUE INDEX IF NOT EXISTS `index_outbox_kind_uuid_operation` ON `outbox` (`kind`, `uuid`, `operation`)",
        "CREATE TABLE IF NOT EXISTS `sync_state` (`key` TEXT NOT NULL, `value` INTEGER NOT NULL, PRIMARY KEY(`key`))",
        "CREATE TABLE IF NOT EXISTS `blob` (`id` TEXT NOT NULL, `bytes` BLOB NOT NULL, PRIMARY KEY(`id`))",
    ]

    /// The mission packs' four tables, Room's too.
    static let packTables = [
        "CREATE TABLE IF NOT EXISTS `pack` (`uuid` TEXT NOT NULL, `userId` INTEGER NOT NULL, `meta` TEXT NOT NULL, `members` TEXT NOT NULL, `itemOrder` TEXT NOT NULL, `seq` INTEGER NOT NULL, `readOnly` INTEGER NOT NULL, `gone` TEXT, `diverged` INTEGER NOT NULL, `openedAt` INTEGER NOT NULL, PRIMARY KEY(`uuid`))",
        "CREATE TABLE IF NOT EXISTS `pack_item` (`packUuid` TEXT NOT NULL, `uuid` TEXT NOT NULL, `kind` TEXT NOT NULL, `name` TEXT NOT NULL, `data` TEXT NOT NULL, `deleted` INTEGER NOT NULL, `info` TEXT, PRIMARY KEY(`packUuid`, `uuid`))",
        "CREATE TABLE IF NOT EXISTS `pack_op_outbox` (`localSeq` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `packUuid` TEXT NOT NULL, `userId` INTEGER NOT NULL, `clientOpId` TEXT NOT NULL, `op` TEXT NOT NULL, `state` TEXT NOT NULL, `reason` TEXT, `dropOrder` INTEGER, `seq` INTEGER)",
        "CREATE UNIQUE INDEX IF NOT EXISTS `index_pack_op_outbox_packUuid_clientOpId` ON `pack_op_outbox` (`packUuid`, `clientOpId`)",
        "CREATE INDEX IF NOT EXISTS `index_pack_op_outbox_packUuid_state` ON `pack_op_outbox` (`packUuid`, `state`)",
        "CREATE TABLE IF NOT EXISTS `pack_own` (`packUuid` TEXT NOT NULL, `itemUuid` TEXT NOT NULL, `own` TEXT NOT NULL, PRIMARY KEY(`packUuid`, `itemUuid`))",
    ]

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("sync") { db in
            for sql in tables { try db.execute(sql: sql) }
        }
        migrator.registerMigration("packs") { db in
            for sql in packTables { try db.execute(sql: sql) }
        }
        // Documents were passed over by the builds before them, with the cursor: it is forgotten once, so they are pulled. A replayed page
        // is harmless (a change at its revision is not applied again).
        migrator.registerMigration("documents") { db in
            try db.execute(sql: "DELETE FROM sync_state WHERE `key` = 'cursor'")
        }
        return migrator
    }

    public var syncStore: GRDBSyncStore { GRDBSyncStore(writer) }
    public var packStore: GRDBPackStore { GRDBPackStore(writer) }
    public var accountScope: GRDBAccountScope { GRDBAccountScope(writer) }
}
