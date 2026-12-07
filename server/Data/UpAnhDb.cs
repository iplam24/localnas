using Microsoft.Data.Sqlite;
using UpAnh.Server.Services;

namespace UpAnh.Server.Data;

public sealed class UpAnhDb
{
    private readonly StorageGuard _storage;
    private readonly object _initLock = new();
    private string? _initializedDbPath;

    public UpAnhDb(StorageGuard storage)
    {
        _storage = storage;
    }

    public SqliteConnection OpenConnection()
    {
        if (!_storage.EnsureOnline())
            throw new InvalidOperationException("Storage is offline.");

        EnsureInitialized();

        var conn = new SqliteConnection($"Data Source={_storage.DbPath};Mode=ReadWriteCreate;Pooling=True");
        conn.Open();
        using var pragma = conn.CreateCommand();
        pragma.CommandText = "PRAGMA busy_timeout=15000; PRAGMA temp_store=MEMORY; PRAGMA foreign_keys = ON;";
        pragma.ExecuteNonQuery();
        return conn;
    }

    public void ResetForVaultSwitch()
    {
        lock (_initLock)
        {
            SqliteConnection.ClearAllPools();
            _initializedDbPath = null;
        }
    }

    public void CopyAuthTablesFrom(string oldDbPath)
    {
        if (!File.Exists(oldDbPath) ||
            string.Equals(oldDbPath, _storage.DbPath, StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        EnsureInitialized();

        var settingsRows = new List<(string Key, string Value)>();
        var tokenRows = new List<(string Name, string Hash, string Prefix, string CreatedAt, string? LastUsedAt)>();

        using (var oldConn = new SqliteConnection($"Data Source={oldDbPath};Mode=ReadOnly"))
        {
            oldConn.Open();
            using (var sCmd = oldConn.CreateCommand())
            {
                sCmd.CommandText = "SELECT key, value FROM settings;";
                using var r = sCmd.ExecuteReader();
                while (r.Read())
                {
                    settingsRows.Add((r.GetString(0), r.GetString(1)));
                }
            }

            using (var tCmd = oldConn.CreateCommand())
            {
                tCmd.CommandText = "SELECT name, token_hash, token_prefix, created_at, last_used_at FROM device_tokens;";
                using var r = tCmd.ExecuteReader();
                while (r.Read())
                {
                    tokenRows.Add((
                        r.GetString(0),
                        r.GetString(1),
                        r.GetString(2),
                        r.GetString(3),
                        r.IsDBNull(4) ? null : r.GetString(4)));
                }
            }
        }

        using var newConn = OpenConnection();
        using var tx = newConn.BeginTransaction();

        foreach (var (key, value) in settingsRows)
        {
            using var cmd = newConn.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = """
                INSERT OR IGNORE INTO settings (key, value) VALUES ($k, $v);
                """;
            cmd.Parameters.AddWithValue("$k", key);
            cmd.Parameters.AddWithValue("$v", value);
            cmd.ExecuteNonQuery();
        }

        foreach (var (name, hash, prefix, createdAt, lastUsedAt) in tokenRows)
        {
            using var cmd = newConn.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = """
                INSERT OR IGNORE INTO device_tokens (name, token_hash, token_prefix, created_at, last_used_at)
                VALUES ($n, $h, $p, $c, $l);
                """;
            cmd.Parameters.AddWithValue("$n", name);
            cmd.Parameters.AddWithValue("$h", hash);
            cmd.Parameters.AddWithValue("$p", prefix);
            cmd.Parameters.AddWithValue("$c", createdAt);
            cmd.Parameters.AddWithValue("$l", (object?)lastUsedAt ?? DBNull.Value);
            cmd.ExecuteNonQuery();
        }

        tx.Commit();
    }

    public void EnsureInitialized()
    {
        var currentDb = _storage.DbPath;
        if (string.Equals(_initializedDbPath, currentDb, StringComparison.OrdinalIgnoreCase) &&
            File.Exists(currentDb))
        {
            return;
        }

        lock (_initLock)
        {
            currentDb = _storage.DbPath;
            if (string.Equals(_initializedDbPath, currentDb, StringComparison.OrdinalIgnoreCase) &&
                File.Exists(currentDb))
            {
                return;
            }

            _storage.EnsureSubdirectories();

            using var conn = new SqliteConnection($"Data Source={currentDb};Mode=ReadWriteCreate;Pooling=True");
            conn.Open();

            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                PRAGMA busy_timeout=15000;
                PRAGMA wal_autocheckpoint=1000;
                PRAGMA temp_store=MEMORY;
                PRAGMA foreign_keys = ON;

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

                CREATE TABLE IF NOT EXISTS folders (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    parent_id INTEGER REFERENCES folders(id) ON DELETE CASCADE,
                    color TEXT NOT NULL DEFAULT '#3b82f6',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_folders_parent ON folders(parent_id, name);

                CREATE TABLE IF NOT EXISTS folder_items (
                    folder_id INTEGER NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
                    media_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
                    added_at TEXT NOT NULL,
                    PRIMARY KEY (folder_id, media_id)
                );
                CREATE INDEX IF NOT EXISTS idx_folder_items_media ON folder_items(media_id);

                CREATE TABLE IF NOT EXISTS shares (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    token TEXT NOT NULL UNIQUE,
                    target_type TEXT NOT NULL,
                    target_id INTEGER,
                    title TEXT NOT NULL,
                    description TEXT,
                    password_hash TEXT,
                    allow_download INTEGER NOT NULL DEFAULT 1,
                    expires_at TEXT,
                    is_active INTEGER NOT NULL DEFAULT 1,
                    view_count INTEGER NOT NULL DEFAULT 0,
                    download_count INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_shares_token ON shares(token);
                CREATE INDEX IF NOT EXISTS idx_shares_target ON shares(target_type, target_id);

                CREATE TABLE IF NOT EXISTS share_items (
                    share_id INTEGER NOT NULL REFERENCES shares(id) ON DELETE CASCADE,
                    media_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
                    PRIMARY KEY (share_id, media_id)
                );
                """;
            cmd.ExecuteNonQuery();

            EnsureColumn(conn, "media_items", "is_favorite", "INTEGER NOT NULL DEFAULT 0");
            EnsureColumn(conn, "media_items", "deleted_at", "TEXT");
            EnsureColumn(conn, "media_items", "storage_root", "TEXT");
            EnsureColumn(conn, "upload_sessions", "storage_root", "TEXT");

            using var idxCmd = conn.CreateCommand();
            idxCmd.CommandText = """
                CREATE INDEX IF NOT EXISTS idx_media_deleted_taken ON media_items(deleted_at, taken_at DESC, id DESC);
                CREATE INDEX IF NOT EXISTS idx_media_favorite ON media_items(is_favorite, deleted_at, taken_at DESC);
                """;
            idxCmd.ExecuteNonQuery();

            _initializedDbPath = currentDb;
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
