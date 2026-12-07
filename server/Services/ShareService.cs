using System.IO.Compression;
using System.Security.Cryptography;
using Microsoft.Data.Sqlite;
using UpAnh.Server.Data;

namespace UpAnh.Server.Services;

public sealed record ShareRow(
    long Id,
    string Token,
    string TargetType,
    long? TargetId,
    string Title,
    string? Description,
    string? PasswordHash,
    bool AllowDownload,
    string? ExpiresAt,
    bool IsActive,
    long ViewCount,
    long DownloadCount,
    string CreatedAt
)
{
    public bool HasPassword => !string.IsNullOrEmpty(PasswordHash);
}

public sealed record ZipFileEntry(string EntryPath, string FullDiskPath);

public sealed class ShareService
{
    private readonly UpAnhDb _db;
    private readonly AuthService _auth;
    private readonly StorageGuard _storage;

    public ShareService(UpAnhDb db, AuthService auth, StorageGuard storage)
    {
        _db = db;
        _auth = auth;
        _storage = storage;
    }

    public static string GenerateToken()
    {
        var bytes = RandomNumberGenerator.GetBytes(9);
        return Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    }

    public static string ShareCookieName(string token) => $"upanh_share_{token}";

    public void SetUnlockCookie(HttpContext ctx, string token)
    {
        var expiry = DateTimeOffset.UtcNow.AddHours(24).ToUnixTimeSeconds();
        var payload = $"{token}:{expiry}";
        var sig = _auth.SignShareToken(payload);
        ctx.Response.Cookies.Append(ShareCookieName(token), $"{expiry}.{sig}", new CookieOptions
        {
            HttpOnly = true,
            SameSite = SameSiteMode.Lax,
            Path = "/",
            Expires = DateTimeOffset.UtcNow.AddHours(24),
            IsEssential = true
        });
    }

    public bool IsUnlocked(HttpContext ctx, ShareRow share)
    {
        if (!share.HasPassword)
            return true;

        if (_auth.IsAdmin(ctx))
            return true;

        if (!ctx.Request.Cookies.TryGetValue(ShareCookieName(share.Token), out var cookieVal) ||
            string.IsNullOrWhiteSpace(cookieVal))
        {
            return false;
        }

        var parts = cookieVal.Split('.', 2);
        if (parts.Length != 2 || !long.TryParse(parts[0], out var expiryUnix))
            return false;

        if (DateTimeOffset.UtcNow.ToUnixTimeSeconds() > expiryUnix)
            return false;

        return _auth.VerifyShareToken($"{share.Token}:{expiryUnix}", parts[1]);
    }

    public static bool IsExpiredOrInactive(ShareRow share)
    {
        if (!share.IsActive)
            return true;

        if (!string.IsNullOrWhiteSpace(share.ExpiresAt) &&
            DateTimeOffset.TryParse(share.ExpiresAt, out var exp) &&
            exp <= DateTimeOffset.UtcNow)
        {
            return true;
        }

        return false;
    }

    public ShareRow? GetShareByToken(string token)
    {
        if (string.IsNullOrWhiteSpace(token))
            return null;

        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT id, token, target_type, target_id, title, description, password_hash, allow_download, expires_at, is_active, view_count, download_count, created_at
            FROM shares
            WHERE token = $token
            LIMIT 1;
            """;
        cmd.Parameters.AddWithValue("$token", token.Trim());
        using var r = cmd.ExecuteReader();
        return r.Read() ? ReadShareRow(r) : null;
    }

    public ShareRow? GetShareById(long id)
    {
        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT id, token, target_type, target_id, title, description, password_hash, allow_download, expires_at, is_active, view_count, download_count, created_at
            FROM shares
            WHERE id = $id
            LIMIT 1;
            """;
        cmd.Parameters.AddWithValue("$id", id);
        using var r = cmd.ExecuteReader();
        return r.Read() ? ReadShareRow(r) : null;
    }

    public List<ShareRecord> ListShares()
    {
        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT
                s.id, s.token, s.target_type, s.target_id, s.title, s.description,
                (s.password_hash IS NOT NULL AND s.password_hash <> '') AS has_pw,
                s.allow_download, s.expires_at, s.is_active, s.view_count, s.download_count, s.created_at,
                CASE
                    WHEN s.target_type = 'media' THEN
                        (SELECT COUNT(*) FROM media_items m WHERE m.id = s.target_id AND m.deleted_at IS NULL)
                    WHEN s.target_type = 'collection' THEN
                        (SELECT COUNT(*) FROM share_items si JOIN media_items m ON m.id = si.media_id WHERE si.share_id = s.id AND m.deleted_at IS NULL)
                    WHEN s.target_type = 'folder' THEN
                        (WITH RECURSIVE tree(fid) AS (
                            SELECT s.target_id
                            UNION ALL
                            SELECT f.id FROM folders f JOIN tree t ON f.parent_id = t.fid
                        )
                        SELECT COUNT(DISTINCT fi.media_id)
                        FROM folder_items fi
                        JOIN media_items m ON m.id = fi.media_id
                        WHERE fi.folder_id IN (SELECT fid FROM tree) AND m.deleted_at IS NULL)
                    ELSE 0
                END AS item_count,
                CASE
                    WHEN s.target_type = 'media' THEN
                        COALESCE((SELECT m.file_name FROM media_items m WHERE m.id = s.target_id), '(Đã xóa)')
                    WHEN s.target_type = 'folder' THEN
                        COALESCE((SELECT f.name FROM folders f WHERE f.id = s.target_id), '(Thư mục đã xóa)')
                    ELSE 'Bộ sưu tập'
                END AS target_name
            FROM shares s
            ORDER BY s.id DESC;
            """;

        var list = new List<ShareRecord>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            list.Add(new ShareRecord(
                r.GetInt64(0),
                r.GetString(1),
                r.GetString(2),
                r.IsDBNull(3) ? null : r.GetInt64(3),
                r.GetString(4),
                r.IsDBNull(5) ? null : r.GetString(5),
                r.GetInt64(6) != 0,
                r.GetInt64(7) != 0,
                r.IsDBNull(8) ? null : r.GetString(8),
                r.GetInt64(9) != 0,
                r.GetInt64(10),
                r.GetInt64(11),
                r.GetString(12),
                r.GetInt64(13),
                r.GetString(14)));
        }
        return list;
    }

    public ShareRecord CreateShare(
        string targetType,
        long? targetId,
        List<long>? mediaIds,
        string? title,
        string? description,
        string? password,
        double? expiresInHours,
        bool allowDownload)
    {
        var cleanType = (targetType ?? string.Empty).Trim().ToLowerInvariant();
        if (cleanType is not ("media" or "folder" or "collection"))
            throw new ArgumentException("Loại chia sẻ phải là 'media', 'folder' hoặc 'collection'.");

        using var conn = _db.OpenConnection();
        using var tx = conn.BeginTransaction();

        string defaultTitle;
        var cleanMediaIds = (mediaIds ?? []).Where(id => id > 0).Distinct().ToList();

        if (cleanType == "media")
        {
            if (targetId is null or <= 0)
                throw new ArgumentException("Thiếu targetId của file cần chia sẻ.");

            using var chk = conn.CreateCommand();
            chk.Transaction = tx;
            chk.CommandText = "SELECT file_name FROM media_items WHERE id = $id AND deleted_at IS NULL LIMIT 1;";
            chk.Parameters.AddWithValue("$id", targetId.Value);
            var res = chk.ExecuteScalar();
            if (res is null || res == DBNull.Value)
                throw new ArgumentException("File không tồn tại hoặc đang trong Thùng rác.");
            defaultTitle = res.ToString()!;
        }
        else if (cleanType == "folder")
        {
            if (targetId is null or <= 0)
                throw new ArgumentException("Thiếu targetId của thư mục cần chia sẻ.");

            using var chk = conn.CreateCommand();
            chk.Transaction = tx;
            chk.CommandText = "SELECT name FROM folders WHERE id = $id LIMIT 1;";
            chk.Parameters.AddWithValue("$id", targetId.Value);
            var res = chk.ExecuteScalar();
            if (res is null || res == DBNull.Value)
                throw new ArgumentException("Thư mục không tồn tại.");
            defaultTitle = res.ToString()!;
        }
        else
        {
            if (cleanMediaIds.Count == 0)
                throw new ArgumentException("Chọn ít nhất 1 mục để tạo liên kết chia sẻ.");

            var validIds = new List<long>();
            foreach (var mid in cleanMediaIds)
            {
                using var chk = conn.CreateCommand();
                chk.Transaction = tx;
                chk.CommandText = "SELECT id FROM media_items WHERE id = $id AND deleted_at IS NULL LIMIT 1;";
                chk.Parameters.AddWithValue("$id", mid);
                if (chk.ExecuteScalar() is not null)
                    validIds.Add(mid);
            }
            if (validIds.Count == 0)
                throw new ArgumentException("Không có mục hợp lệ để chia sẻ.");

            cleanMediaIds = validIds;
            targetId = null;
            defaultTitle = $"Bộ sưu tập ({cleanMediaIds.Count} mục)";
        }

        var token = GenerateToken();
        var finalTitle = string.IsNullOrWhiteSpace(title) ? defaultTitle : title.Trim();
        var cleanDesc = string.IsNullOrWhiteSpace(description) ? null : description.Trim();
        var pwHash = string.IsNullOrWhiteSpace(password) ? null : AuthService.HashSecret(password);
        string? expiresAt = expiresInHours is > 0
            ? DateTimeOffset.UtcNow.AddHours(expiresInHours.Value).ToString("O")
            : null;
        var now = DateTimeOffset.UtcNow.ToString("O");

        using var ins = conn.CreateCommand();
        ins.Transaction = tx;
        ins.CommandText = """
            INSERT INTO shares (token, target_type, target_id, title, description, password_hash, allow_download, expires_at, is_active, view_count, download_count, created_at)
            VALUES ($token, $type, $tid, $title, $desc, $pw, $dl, $exp, 1, 0, 0, $now);
            SELECT last_insert_rowid();
            """;
        ins.Parameters.AddWithValue("$token", token);
        ins.Parameters.AddWithValue("$type", cleanType);
        ins.Parameters.AddWithValue("$tid", (object?)targetId ?? DBNull.Value);
        ins.Parameters.AddWithValue("$title", finalTitle);
        ins.Parameters.AddWithValue("$desc", (object?)cleanDesc ?? DBNull.Value);
        ins.Parameters.AddWithValue("$pw", (object?)pwHash ?? DBNull.Value);
        ins.Parameters.AddWithValue("$dl", allowDownload ? 1 : 0);
        ins.Parameters.AddWithValue("$exp", (object?)expiresAt ?? DBNull.Value);
        ins.Parameters.AddWithValue("$now", now);
        var shareId = Convert.ToInt64(ins.ExecuteScalar());

        if (cleanType == "collection")
        {
            foreach (var mid in cleanMediaIds)
            {
                using var si = conn.CreateCommand();
                si.Transaction = tx;
                si.CommandText = "INSERT OR IGNORE INTO share_items (share_id, media_id) VALUES ($sid, $mid);";
                si.Parameters.AddWithValue("$sid", shareId);
                si.Parameters.AddWithValue("$mid", mid);
                si.ExecuteNonQuery();
            }
        }

        tx.Commit();
        return ListShares().First(s => s.Id == shareId);
    }

    public ShareRecord? UpdateShare(
        long id,
        string? title,
        string? description,
        string? password,
        bool clearPassword,
        bool? allowDownload,
        bool? isActive,
        double? expiresInHours,
        bool clearExpiry)
    {
        var existing = GetShareById(id);
        if (existing is null)
            return null;

        var nextTitle = string.IsNullOrWhiteSpace(title) ? existing.Title : title.Trim();
        var nextDesc = description is null ? existing.Description : (string.IsNullOrWhiteSpace(description) ? null : description.Trim());
        var nextPwHash = existing.PasswordHash;
        if (clearPassword)
            nextPwHash = null;
        else if (!string.IsNullOrWhiteSpace(password))
            nextPwHash = AuthService.HashSecret(password);

        var nextAllowDl = allowDownload ?? existing.AllowDownload;
        var nextActive = isActive ?? existing.IsActive;
        var nextExpires = existing.ExpiresAt;
        if (clearExpiry)
            nextExpires = null;
        else if (expiresInHours is > 0)
            nextExpires = DateTimeOffset.UtcNow.AddHours(expiresInHours.Value).ToString("O");

        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            UPDATE shares
            SET title = $title,
                description = $desc,
                password_hash = $pw,
                allow_download = $dl,
                expires_at = $exp,
                is_active = $active
            WHERE id = $id;
            """;
        cmd.Parameters.AddWithValue("$title", nextTitle);
        cmd.Parameters.AddWithValue("$desc", (object?)nextDesc ?? DBNull.Value);
        cmd.Parameters.AddWithValue("$pw", (object?)nextPwHash ?? DBNull.Value);
        cmd.Parameters.AddWithValue("$dl", nextAllowDl ? 1 : 0);
        cmd.Parameters.AddWithValue("$exp", (object?)nextExpires ?? DBNull.Value);
        cmd.Parameters.AddWithValue("$active", nextActive ? 1 : 0);
        cmd.Parameters.AddWithValue("$id", id);
        cmd.ExecuteNonQuery();

        return ListShares().FirstOrDefault(s => s.Id == id);
    }

    public bool DeleteShare(long id)
    {
        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM shares WHERE id = $id;";
        cmd.Parameters.AddWithValue("$id", id);
        return cmd.ExecuteNonQuery() > 0;
    }

    public void IncrementView(long shareId)
    {
        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE shares SET view_count = view_count + 1 WHERE id = $id;";
        cmd.Parameters.AddWithValue("$id", shareId);
        cmd.ExecuteNonQuery();
    }

    public void IncrementDownload(long shareId)
    {
        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE shares SET download_count = download_count + 1 WHERE id = $id;";
        cmd.Parameters.AddWithValue("$id", shareId);
        cmd.ExecuteNonQuery();
    }

    public bool IsSubfolderInShare(SqliteConnection conn, long rootFolderId, long candidateFolderId)
    {
        if (rootFolderId == candidateFolderId)
            return true;

        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            WITH RECURSIVE tree(fid) AS (
                SELECT $root
                UNION ALL
                SELECT f.id FROM folders f JOIN tree t ON f.parent_id = t.fid
            )
            SELECT 1 FROM tree WHERE fid = $cand LIMIT 1;
            """;
        cmd.Parameters.AddWithValue("$root", rootFolderId);
        cmd.Parameters.AddWithValue("$cand", candidateFolderId);
        return cmd.ExecuteScalar() is not null;
    }

    public bool IsMediaAllowedInShare(SqliteConnection conn, ShareRow share, long mediaId)
    {
        using var cmd = conn.CreateCommand();
        if (share.TargetType == "media")
        {
            if (share.TargetId != mediaId)
                return false;
            cmd.CommandText = "SELECT 1 FROM media_items WHERE id = $mid AND deleted_at IS NULL LIMIT 1;";
            cmd.Parameters.AddWithValue("$mid", mediaId);
            return cmd.ExecuteScalar() is not null;
        }

        if (share.TargetType == "collection")
        {
            cmd.CommandText = """
                SELECT 1
                FROM share_items si
                JOIN media_items m ON m.id = si.media_id
                WHERE si.share_id = $sid AND si.media_id = $mid AND m.deleted_at IS NULL
                LIMIT 1;
                """;
            cmd.Parameters.AddWithValue("$sid", share.Id);
            cmd.Parameters.AddWithValue("$mid", mediaId);
            return cmd.ExecuteScalar() is not null;
        }

        if (share.TargetType == "folder" && share.TargetId is long rootFolderId)
        {
            cmd.CommandText = """
                WITH RECURSIVE tree(fid) AS (
                    SELECT $root
                    UNION ALL
                    SELECT f.id FROM folders f JOIN tree t ON f.parent_id = t.fid
                )
                SELECT 1
                FROM folder_items fi
                JOIN media_items m ON m.id = fi.media_id
                WHERE fi.folder_id IN (SELECT fid FROM tree)
                  AND fi.media_id = $mid
                  AND m.deleted_at IS NULL
                LIMIT 1;
                """;
            cmd.Parameters.AddWithValue("$root", rootFolderId);
            cmd.Parameters.AddWithValue("$mid", mediaId);
            return cmd.ExecuteScalar() is not null;
        }

        return false;
    }

    public List<ZipFileEntry> CollectFilesForShare(SqliteConnection conn, ShareRow share, long? subfolderId)
    {
        var entries = new List<ZipFileEntry>();
        if (share.TargetType == "media" && share.TargetId is long mid)
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "SELECT file_name, relative_path, storage_root FROM media_items WHERE id = $id AND deleted_at IS NULL LIMIT 1;";
            cmd.Parameters.AddWithValue("$id", mid);
            using var r = cmd.ExecuteReader();
            if (r.Read())
            {
                var full = _storage.ResolvePath(r.IsDBNull(2) ? null : r.GetString(2), r.GetString(1));
                if (File.Exists(full))
                    entries.Add(new ZipFileEntry(SanitizeEntryName(r.GetString(0)), full));
            }
            return entries;
        }

        if (share.TargetType == "collection")
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                SELECT m.file_name, m.relative_path, m.storage_root
                FROM share_items si
                JOIN media_items m ON m.id = si.media_id
                WHERE si.share_id = $sid AND m.deleted_at IS NULL
                ORDER BY m.taken_at DESC, m.id DESC;
                """;
            cmd.Parameters.AddWithValue("$sid", share.Id);
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var full = _storage.ResolvePath(r.IsDBNull(2) ? null : r.GetString(2), r.GetString(1));
                if (File.Exists(full))
                    entries.Add(new ZipFileEntry(SanitizeEntryName(r.GetString(0)), full));
            }
            return entries;
        }

        if (share.TargetType == "folder" && share.TargetId is long rootId)
        {
            var startFolderId = subfolderId ?? rootId;
            return CollectFolderFilesRecursive(conn, startFolderId, includeRootFolderPrefix: false);
        }

        return entries;
    }

    public List<ZipFileEntry> CollectFilesForOwnerZip(SqliteConnection conn, List<long>? mediaIds, long? folderId)
    {
        if (folderId is long fid)
            return CollectFolderFilesRecursive(conn, fid, includeRootFolderPrefix: false);

        var cleanIds = (mediaIds ?? []).Where(id => id > 0).Distinct().ToList();
        var entries = new List<ZipFileEntry>();
        if (cleanIds.Count == 0)
            return entries;

        const int batchSize = 200;
        for (int i = 0; i < cleanIds.Count; i += batchSize)
        {
            var slice = cleanIds.Skip(i).Take(batchSize).ToList();
            using var cmd = conn.CreateCommand();
            var paramNames = new List<string>(slice.Count);
            for (int j = 0; j < slice.Count; j++)
            {
                var p = $"$id{j}";
                paramNames.Add(p);
                cmd.Parameters.AddWithValue(p, slice[j]);
            }
            cmd.CommandText = $"""
                SELECT file_name, relative_path, storage_root
                FROM media_items
                WHERE id IN ({string.Join(",", paramNames)}) AND deleted_at IS NULL;
                """;
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var full = _storage.ResolvePath(r.IsDBNull(2) ? null : r.GetString(2), r.GetString(1));
                if (File.Exists(full))
                    entries.Add(new ZipFileEntry(SanitizeEntryName(r.GetString(0)), full));
            }
        }
        return entries;
    }

    private List<ZipFileEntry> CollectFolderFilesRecursive(SqliteConnection conn, long rootFolderId, bool includeRootFolderPrefix)
    {
        var entries = new List<ZipFileEntry>();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            WITH RECURSIVE tree(fid, rel_dir) AS (
                SELECT id, CASE WHEN $incRoot = 1 THEN name ELSE '' END
                FROM folders WHERE id = $root
                UNION ALL
                SELECT f.id,
                       CASE WHEN t.rel_dir = '' THEN f.name ELSE t.rel_dir || '/' || f.name END
                FROM folders f
                JOIN tree t ON f.parent_id = t.fid
            )
            SELECT t.rel_dir, m.file_name, m.relative_path, m.storage_root
            FROM tree t
            JOIN folder_items fi ON fi.folder_id = t.fid
            JOIN media_items m ON m.id = fi.media_id
            WHERE m.deleted_at IS NULL
            ORDER BY t.rel_dir ASC, m.taken_at DESC, m.id DESC;
            """;
        cmd.Parameters.AddWithValue("$root", rootFolderId);
        cmd.Parameters.AddWithValue("$incRoot", includeRootFolderPrefix ? 1 : 0);

        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            var relDir = r.GetString(0);
            var fileName = SanitizeEntryName(r.GetString(1));
            var full = _storage.ResolvePath(r.IsDBNull(3) ? null : r.GetString(3), r.GetString(2));
            if (!File.Exists(full))
                continue;

            var entryPath = string.IsNullOrEmpty(relDir)
                ? fileName
                : $"{SanitizeZipSubpath(relDir)}/{fileName}";
            entries.Add(new ZipFileEntry(entryPath, full));
        }

        return entries;
    }

    public static IResult BuildTempZipResult(List<ZipFileEntry> entries, string downloadTitle)
    {
        if (entries.Count == 0)
            return Results.NotFound(new { error = "Không có tệp khả dụng để nén ZIP." });

        var tempZipPath = Path.Combine(Path.GetTempPath(), $"upanh-zip-{Guid.NewGuid():N}.zip");
        try
        {
            var usedNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            using (var fs = new FileStream(tempZipPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            using (var archive = new ZipArchive(fs, ZipArchiveMode.Create, leaveOpen: false))
            {
                foreach (var entry in entries)
                {
                    if (!File.Exists(entry.FullDiskPath))
                        continue;

                    var uniquePath = MakeUniqueEntryPath(entry.EntryPath, usedNames);
                    var zipEntry = archive.CreateEntry(uniquePath, CompressionLevel.NoCompression);
                    using var entryStream = zipEntry.Open();
                    using var srcStream = new FileStream(entry.FullDiskPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
                    srcStream.CopyTo(entryStream);
                }
            }

            var safeDownload = SanitizeEntryName(downloadTitle);
            if (string.IsNullOrWhiteSpace(safeDownload))
                safeDownload = "upanh-share";
            if (!safeDownload.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
                safeDownload += ".zip";

            var readStream = new FileStream(
                tempZipPath,
                FileMode.Open,
                FileAccess.Read,
                FileShare.Read,
                bufferSize: 64 * 1024,
                FileOptions.DeleteOnClose | FileOptions.Asynchronous);

            return Results.Stream(readStream, "application/zip", fileDownloadName: safeDownload);
        }
        catch
        {
            try
            {
                if (File.Exists(tempZipPath))
                    File.Delete(tempZipPath);
            }
            catch
            {
                // Ignore temp cleanup failure
            }
            throw;
        }
    }

    private static string MakeUniqueEntryPath(string candidate, HashSet<string> usedNames)
    {
        if (usedNames.Add(candidate))
            return candidate;

        var dir = Path.GetDirectoryName(candidate)?.Replace('\\', '/');
        var file = Path.GetFileNameWithoutExtension(candidate);
        var ext = Path.GetExtension(candidate);

        for (int i = 2; i < 10_000; i++)
        {
            var nextName = $"{file} ({i}){ext}";
            var nextPath = string.IsNullOrEmpty(dir) ? nextName : $"{dir}/{nextName}";
            if (usedNames.Add(nextPath))
                return nextPath;
        }

        var fallback = $"{file}_{Guid.NewGuid():N}{ext}";
        var fallbackPath = string.IsNullOrEmpty(dir) ? fallback : $"{dir}/{fallback}";
        usedNames.Add(fallbackPath);
        return fallbackPath;
    }

    private static string SanitizeEntryName(string name)
    {
        var invalid = Path.GetInvalidFileNameChars();
        var clean = new string(name.Select(ch => invalid.Contains(ch) ? '_' : ch).ToArray()).Trim();
        return string.IsNullOrWhiteSpace(clean) ? "file" : clean;
    }

    private static string SanitizeZipSubpath(string relDir)
    {
        var segments = relDir.Split(['/', '\\'], StringSplitOptions.RemoveEmptyEntries)
            .Select(SanitizeEntryName);
        return string.Join('/', segments);
    }

    private static ShareRow ReadShareRow(SqliteDataReader r) => new(
        r.GetInt64(0),
        r.GetString(1),
        r.GetString(2),
        r.IsDBNull(3) ? null : r.GetInt64(3),
        r.GetString(4),
        r.IsDBNull(5) ? null : r.GetString(5),
        r.IsDBNull(6) ? null : r.GetString(6),
        r.GetInt64(7) != 0,
        r.IsDBNull(8) ? null : r.GetString(8),
        r.GetInt64(9) != 0,
        r.GetInt64(10),
        r.GetInt64(11),
        r.GetString(12));
}
