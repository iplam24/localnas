using Microsoft.Data.Sqlite;
using UpAnh.Server.Services;

namespace UpAnh.Server.Data;

public sealed class UpAnhDb
{
    private readonly StorageGuard _storage;
    private readonly object _initLock = new();
    private volatile bool _initialized;

    public UpAnhDb(StorageGuard storage)
    {
        _storage = storage;
    }

    public SqliteConnection OpenConnection()
    {
        if (!_storage.EnsureOnline())
            throw new InvalidOperationException("Storage is offline.");

        EnsureInitialized();

        var conn = new SqliteConnection($"Data Source={_storage.DbPath};Mode=ReadWriteCreate;Cache=Shared");
        conn.Open();
        using var pragma = conn.CreateCommand();
        pragma.CommandText = "PRAGMA busy_timeout=5000; PRAGMA temp_store=MEMORY;";
        pragma.ExecuteNonQuery();
        return conn;
    }

    public void EnsureInitialized()
    {
        if (_initialized && File.Exists(_storage.DbPath))
            return;

        lock (_initLock)
        {
            if (_initialized && File.Exists(_storage.DbPath))
                return;

            _storage.EnsureSubdirectories();

            using var conn = new SqliteConnection($"Data Source={_storage.DbPath};Mode=ReadWriteCreate;Cache=Shared");
            conn.Open();

            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                PRAGMA busy_timeout=5000;
                PRAGMA temp_store=MEMORY;

                CREATE TABLE IF NOT EXISTS settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS device_tokens (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    token_hash TEXT NOT NULL UNIQUE,
                    token_prefix TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    last_used_at TEXT
                );

                CREATE TABLE IF NOT EXISTS media_items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    sha256 TEXT NOT NULL UNIQUE,
                    file_name TEXT NOT NULL,
                    relative_path TEXT NOT NULL,
                    thumb_path TEXT,
                    mime_type TEXT NOT NULL,
                    media_type TEXT NOT NULL,
                    file_size INTEGER NOT NULL,
                    width INTEGER,
                    height INTEGER,
                    taken_at TEXT NOT NULL,
                    uploaded_at TEXT NOT NULL,
                    album_name TEXT,
                    device_name TEXT,
                    is_favorite INTEGER NOT NULL DEFAULT 0,
                    deleted_at TEXT
                );

                CREATE INDEX IF NOT EXISTS idx_media_taken_at ON media_items(taken_at DESC, id DESC);
                CREATE INDEX IF NOT EXISTS idx_media_type ON media_items(media_type, taken_at DESC);
                CREATE INDEX IF NOT EXISTS idx_media_album ON media_items(album_name, taken_at DESC);

                CREATE TABLE IF NOT EXISTS upload_sessions (
                    upload_id TEXT PRIMARY KEY,
                    sha256 TEXT NOT NULL,
                    file_name TEXT NOT NULL,
                    file_size INTEGER NOT NULL,
                    mime_type TEXT NOT NULL,
                    taken_at TEXT,
                    album_name TEXT,
                    device_name TEXT,
                    received_bytes INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE INDEX IF NOT EXISTS idx_upload_sha_size ON upload_sessions(sha256, file_size);
                """;
            cmd.ExecuteNonQuery();

            EnsureColumn(conn, "media_items", "is_favorite", "INTEGER NOT NULL DEFAULT 0");
            EnsureColumn(conn, "media_items", "deleted_at", "TEXT");

            using var idxCmd = conn.CreateCommand();
            idxCmd.CommandText = """
                CREATE INDEX IF NOT EXISTS idx_media_deleted_taken ON media_items(deleted_at, taken_at DESC, id DESC);
                CREATE INDEX IF NOT EXISTS idx_media_favorite ON media_items(is_favorite, deleted_at, taken_at DESC);
                """;
            idxCmd.ExecuteNonQuery();

            _initialized = true;
        }
    }

    private static void EnsureColumn(SqliteConnection conn, string table, string column, string definition)
    {
        using var check = conn.CreateCommand();
        check.CommandText = $"PRAGMA table_info({table});";
        using var reader = check.ExecuteReader();
        while (reader.Read())
        {
            if (string.Equals(reader.GetString(1), column, StringComparison.OrdinalIgnoreCase))
                return;
        }
        reader.Close();

        using var alter = conn.CreateCommand();
        alter.CommandText = $"ALTER TABLE {table} ADD COLUMN {column} {definition};";
        alter.ExecuteNonQuery();
    }
}
