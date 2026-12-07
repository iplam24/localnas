using Microsoft.Data.Sqlite;
using UpAnh.Server.Data;
using UpAnh.Server.Services;

namespace UpAnh.Server.Endpoints;

public sealed record CreateFolderRequest(string Name, long? ParentId = null, string? Color = null);
public sealed record UpdateFolderRequest(string? Name = null, long? ParentId = null, bool MoveToRoot = false, string? Color = null);
public sealed record FolderMediaIdsRequest(List<long> MediaIds);

public static class FolderEndpoints
{
    private const string MediaSelectColumns =
        "m.id, m.sha256, m.file_name, m.relative_path, m.thumb_path, m.mime_type, m.media_type, m.file_size, m.width, m.height, m.taken_at, m.uploaded_at, m.album_name, m.device_name, m.is_favorite, m.deleted_at, m.storage_root";

    public static void MapFolderEndpoints(this WebApplication app)
    {
        app.MapGet("/api/folders", (long? parentId, int? flat, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            using var conn = db.OpenConnection();

            if (flat == 1)
            {
                var all = ListAllFoldersFlat(conn);
                return Results.Ok(new { folders = all });
            }

            if (parentId is long pid && GetFolderSummary(conn, pid) is null)
                return Results.NotFound(new { error = "Thư mục không tồn tại." });

            return Results.Ok(BuildFolderViewPayload(conn, parentId));
        });

        app.MapGet("/api/folders/{id:long}", (long id, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            using var conn = db.OpenConnection();
            var folder = GetFolderSummary(conn, id);
            if (folder is null)
                return Results.NotFound(new { error = "Thư mục không tồn tại." });

            return Results.Ok(BuildFolderViewPayload(conn, id));
        });

        app.MapPost("/api/folders", (CreateFolderRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var cleanName = (req.Name ?? string.Empty).Trim();
            if (string.IsNullOrWhiteSpace(cleanName))
                return Results.BadRequest(new { error = "Tên thư mục không được để trống." });

            var cleanColor = NormalizeColor(req.Color);
            var now = DateTimeOffset.UtcNow.ToString("O");

            using var conn = db.OpenConnection();
            if (req.ParentId is long pid && GetFolderSummary(conn, pid) is null)
                return Results.BadRequest(new { error = "Thư mục cha không tồn tại." });

            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                INSERT INTO folders (name, parent_id, color, created_at, updated_at)
                VALUES ($name, $pid, $color, $now, $now);
                SELECT last_insert_rowid();
                """;
            cmd.Parameters.AddWithValue("$name", cleanName);
            cmd.Parameters.AddWithValue("$pid", (object?)req.ParentId ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$color", cleanColor);
            cmd.Parameters.AddWithValue("$now", now);
            var newId = Convert.ToInt64(cmd.ExecuteScalar());

            var created = GetFolderSummary(conn, newId);
            return Results.Ok(new { folder = created });
        });

        app.MapPatch("/api/folders/{id:long}", (long id, UpdateFolderRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            using var conn = db.OpenConnection();
            var existing = GetFolderSummary(conn, id);
            if (existing is null)
                return Results.NotFound(new { error = "Thư mục không tồn tại." });

            var nextName = string.IsNullOrWhiteSpace(req.Name) ? existing.Name : req.Name.Trim();
            var nextColor = string.IsNullOrWhiteSpace(req.Color) ? existing.Color : NormalizeColor(req.Color);
            var nextParent = existing.ParentId;

            if (req.MoveToRoot)
            {
                nextParent = null;
            }
            else if (req.ParentId is long newPid)
            {
                if (newPid == id || IsDescendant(conn, id, newPid))
                    return Results.BadRequest(new { error = "Không thể di chuyển thư mục vào chính nó hoặc thư mục con." });
                if (GetFolderSummary(conn, newPid) is null)
                    return Results.BadRequest(new { error = "Thư mục đích không tồn tại." });
                nextParent = newPid;
            }

            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                UPDATE folders
                SET name = $name, parent_id = $pid, color = $color, updated_at = $now
                WHERE id = $id;
                """;
            cmd.Parameters.AddWithValue("$name", nextName);
            cmd.Parameters.AddWithValue("$pid", (object?)nextParent ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$color", nextColor);
            cmd.Parameters.AddWithValue("$now", DateTimeOffset.UtcNow.ToString("O"));
            cmd.Parameters.AddWithValue("$id", id);
            cmd.ExecuteNonQuery();

            return Results.Ok(new { folder = GetFolderSummary(conn, id) });
        });

        app.MapDelete("/api/folders/{id:long}", (long id, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            using var conn = db.OpenConnection();
            if (GetFolderSummary(conn, id) is null)
                return Results.NotFound(new { error = "Thư mục không tồn tại." });

            using var tx = conn.BeginTransaction();

            // Clean up shares targeting this folder or any recursive subfolder
            using (var delShares = conn.CreateCommand())
            {
                delShares.Transaction = tx;
                delShares.CommandText = """
                    WITH RECURSIVE tree(fid) AS (
                        SELECT $id
                        UNION ALL
                        SELECT f.id FROM folders f JOIN tree t ON f.parent_id = t.fid
                    )
                    DELETE FROM shares
                    WHERE target_type = 'folder' AND target_id IN (SELECT fid FROM tree);
                    """;
                delShares.Parameters.AddWithValue("$id", id);
                delShares.ExecuteNonQuery();
            }

            // Delete folder (ON DELETE CASCADE removes subfolders and folder_items links; media_items stay intact)
            using (var delFolder = conn.CreateCommand())
            {
                delFolder.Transaction = tx;
                delFolder.CommandText = "DELETE FROM folders WHERE id = $id;";
                delFolder.Parameters.AddWithValue("$id", id);
                delFolder.ExecuteNonQuery();
            }

            tx.Commit();
            return Results.Ok(new { ok = true });
        });

        app.MapPost("/api/folders/{id:long}/items", (long id, FolderMediaIdsRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var mediaIds = (req.MediaIds ?? []).Where(x => x > 0).Distinct().ToList();
            if (mediaIds.Count == 0)
                return Results.Ok(new { added = 0 });

            using var conn = db.OpenConnection();
            if (GetFolderSummary(conn, id) is null)
                return Results.NotFound(new { error = "Thư mục không tồn tại." });

            var now = DateTimeOffset.UtcNow.ToString("O");
            var added = 0;
            using var tx = conn.BeginTransaction();
            foreach (var mid in mediaIds)
            {
                using var cmd = conn.CreateCommand();
                cmd.Transaction = tx;
                cmd.CommandText = """
                    INSERT OR IGNORE INTO folder_items (folder_id, media_id, added_at)
                    SELECT $fid, id, $now FROM media_items WHERE id = $mid AND deleted_at IS NULL;
                    """;
                cmd.Parameters.AddWithValue("$fid", id);
                cmd.Parameters.AddWithValue("$mid", mid);
                cmd.Parameters.AddWithValue("$now", now);
                added += cmd.ExecuteNonQuery();
            }

            using (var upd = conn.CreateCommand())
            {
                upd.Transaction = tx;
                upd.CommandText = "UPDATE folders SET updated_at = $now WHERE id = $fid;";
                upd.Parameters.AddWithValue("$now", now);
                upd.Parameters.AddWithValue("$fid", id);
                upd.ExecuteNonQuery();
            }
            tx.Commit();

            return Results.Ok(new { added });
        });

        app.MapPost("/api/folders/{id:long}/items/remove", (long id, FolderMediaIdsRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var mediaIds = (req.MediaIds ?? []).Where(x => x > 0).Distinct().ToList();
            if (mediaIds.Count == 0)
                return Results.Ok(new { removed = 0 });

            using var conn = db.OpenConnection();
            var removed = 0;
            const int batchSize = 200;
            for (int i = 0; i < mediaIds.Count; i += batchSize)
            {
                var slice = mediaIds.Skip(i).Take(batchSize).ToList();
                using var cmd = conn.CreateCommand();
                var pNames = new List<string>(slice.Count);
                for (int j = 0; j < slice.Count; j++)
                {
                    var p = $"$m{j}";
                    pNames.Add(p);
                    cmd.Parameters.AddWithValue(p, slice[j]);
                }
                cmd.Parameters.AddWithValue("$fid", id);
                cmd.CommandText = $"DELETE FROM folder_items WHERE folder_id = $fid AND media_id IN ({string.Join(",", pNames)});";
                removed += cmd.ExecuteNonQuery();
            }

            return Results.Ok(new { removed });
        });
    }

    public static object BuildFolderViewPayload(SqliteConnection conn, long? folderId, long? rootStopId = null)
    {
        FolderInfo? current = folderId is long fid ? GetFolderSummary(conn, fid) : null;
        var breadcrumbs = BuildBreadcrumbs(conn, folderId, rootStopId);
        var childFolders = ListChildFolders(conn, folderId);
        var items = folderId is long fId ? ListFolderMedia(conn, fId) : [];

        return new
        {
            folder = current,
            breadcrumbs,
            folders = childFolders,
            items
        };
    }

    public static FolderInfo? GetFolderSummary(SqliteConnection conn, long folderId)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT f.id, f.name, f.parent_id, f.color, f.created_at, f.updated_at,
                   (SELECT COUNT(*) FROM folder_items fi JOIN media_items m ON m.id = fi.media_id WHERE fi.folder_id = f.id AND m.deleted_at IS NULL) AS item_cnt,
                   (SELECT COUNT(*) FROM folders cf WHERE cf.parent_id = f.id) AS sub_cnt,
                   (SELECT s.token FROM shares s WHERE s.target_type = 'folder' AND s.target_id = f.id AND s.is_active = 1 AND (s.expires_at IS NULL OR s.expires_at > $now) ORDER BY s.id DESC LIMIT 1) AS share_token
            FROM folders f
            WHERE f.id = $id
            LIMIT 1;
            """;
        cmd.Parameters.AddWithValue("$id", folderId);
        cmd.Parameters.AddWithValue("$now", DateTimeOffset.UtcNow.ToString("O"));
        using var r = cmd.ExecuteReader();
        if (!r.Read())
            return null;

        var id = r.GetInt64(0);
        return new FolderInfo(
            id,
            r.GetString(1),
            r.IsDBNull(2) ? null : r.GetInt64(2),
            r.GetString(3),
            r.GetString(4),
            r.GetString(5),
            r.GetInt64(6),
            r.GetInt64(7),
            GetFolderPreviewIds(conn, id),
            r.IsDBNull(8) ? null : r.GetString(8));
    }

    public static List<FolderInfo> ListChildFolders(SqliteConnection conn, long? parentId)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = parentId is null
            ? """
              SELECT f.id, f.name, f.parent_id, f.color, f.created_at, f.updated_at,
                     (SELECT COUNT(*) FROM folder_items fi JOIN media_items m ON m.id = fi.media_id WHERE fi.folder_id = f.id AND m.deleted_at IS NULL),
                     (SELECT COUNT(*) FROM folders cf WHERE cf.parent_id = f.id),
                     (SELECT s.token FROM shares s WHERE s.target_type = 'folder' AND s.target_id = f.id AND s.is_active = 1 AND (s.expires_at IS NULL OR s.expires_at > $now) ORDER BY s.id DESC LIMIT 1)
              FROM folders f
              WHERE f.parent_id IS NULL
              ORDER BY f.name COLLATE NOCASE ASC, f.id ASC;
              """
            : """
              SELECT f.id, f.name, f.parent_id, f.color, f.created_at, f.updated_at,
                     (SELECT COUNT(*) FROM folder_items fi JOIN media_items m ON m.id = fi.media_id WHERE fi.folder_id = f.id AND m.deleted_at IS NULL),
                     (SELECT COUNT(*) FROM folders cf WHERE cf.parent_id = f.id),
                     (SELECT s.token FROM shares s WHERE s.target_type = 'folder' AND s.target_id = f.id AND s.is_active = 1 AND (s.expires_at IS NULL OR s.expires_at > $now) ORDER BY s.id DESC LIMIT 1)
              FROM folders f
              WHERE f.parent_id = $pid
              ORDER BY f.name COLLATE NOCASE ASC, f.id ASC;
              """;
        cmd.Parameters.AddWithValue("$now", DateTimeOffset.UtcNow.ToString("O"));
        if (parentId is long pid)
            cmd.Parameters.AddWithValue("$pid", pid);

        var rows = new List<FolderInfo>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            var id = r.GetInt64(0);
            rows.Add(new FolderInfo(
                id,
                r.GetString(1),
                r.IsDBNull(2) ? null : r.GetInt64(2),
                r.GetString(3),
                r.GetString(4),
                r.GetString(5),
                r.GetInt64(6),
                r.GetInt64(7),
                [],
                r.IsDBNull(8) ? null : r.GetString(8)));
        }
        r.Close();

        return rows.Select(f => f with { PreviewMediaIds = GetFolderPreviewIds(conn, f.Id) }).ToList();
    }

    private static List<FolderInfo> ListAllFoldersFlat(SqliteConnection conn)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT f.id, f.name, f.parent_id, f.color, f.created_at, f.updated_at,
                   (SELECT COUNT(*) FROM folder_items fi JOIN media_items m ON m.id = fi.media_id WHERE fi.folder_id = f.id AND m.deleted_at IS NULL),
                   (SELECT COUNT(*) FROM folders cf WHERE cf.parent_id = f.id),
                   (SELECT s.token FROM shares s WHERE s.target_type = 'folder' AND s.target_id = f.id AND s.is_active = 1 AND (s.expires_at IS NULL OR s.expires_at > $now) ORDER BY s.id DESC LIMIT 1)
            FROM folders f
            ORDER BY f.name COLLATE NOCASE ASC, f.id ASC;
            """;
        cmd.Parameters.AddWithValue("$now", DateTimeOffset.UtcNow.ToString("O"));

        var list = new List<FolderInfo>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            list.Add(new FolderInfo(
                r.GetInt64(0),
                r.GetString(1),
                r.IsDBNull(2) ? null : r.GetInt64(2),
                r.GetString(3),
                r.GetString(4),
                r.GetString(5),
                r.GetInt64(6),
                r.GetInt64(7),
                [],
                r.IsDBNull(8) ? null : r.GetString(8)));
        }
        return list;
    }

    private static List<long> GetFolderPreviewIds(SqliteConnection conn, long folderId)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            WITH RECURSIVE tree(fid) AS (
                SELECT $fid
                UNION ALL
                SELECT f.id FROM folders f JOIN tree t ON f.parent_id = t.fid
            )
            SELECT m.id
            FROM folder_items fi
            JOIN media_items m ON m.id = fi.media_id
            WHERE fi.folder_id IN (SELECT fid FROM tree)
              AND m.deleted_at IS NULL
              AND m.thumb_path IS NOT NULL
            ORDER BY fi.added_at DESC, m.id DESC
            LIMIT 4;
            """;
        cmd.Parameters.AddWithValue("$fid", folderId);
        var ids = new List<long>(4);
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            var id = r.GetInt64(0);
            if (!ids.Contains(id))
                ids.Add(id);
        }
        return ids;
    }

    public static List<MediaItem> ListFolderMedia(SqliteConnection conn, long folderId)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = $"""
            SELECT {MediaSelectColumns}
            FROM folder_items fi
            JOIN media_items m ON m.id = fi.media_id
            WHERE fi.folder_id = $fid AND m.deleted_at IS NULL
            ORDER BY m.taken_at DESC, m.id DESC;
            """;
        cmd.Parameters.AddWithValue("$fid", folderId);

        var items = new List<MediaItem>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            items.Add(ReadMedia(r));
        }
        return items;
    }

    public static List<BreadcrumbItem> BuildBreadcrumbs(SqliteConnection conn, long? folderId, long? rootStopId = null)
    {
        var chain = new List<BreadcrumbItem>();
        var cursor = folderId;
        var guard = 0;

        while (cursor is long cid && guard++ < 32)
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "SELECT id, name, parent_id FROM folders WHERE id = $id LIMIT 1;";
            cmd.Parameters.AddWithValue("$id", cid);
            using var r = cmd.ExecuteReader();
            if (!r.Read())
                break;

            var id = r.GetInt64(0);
            var name = r.GetString(1);
            var parentId = r.IsDBNull(2) ? (long?)null : r.GetInt64(2);
            chain.Add(new BreadcrumbItem(id, name));

            if (rootStopId is long stopId && id == stopId)
                break;
            cursor = parentId;
        }

        chain.Reverse();
        if (rootStopId is null)
        {
            chain.Insert(0, new BreadcrumbItem(null, "Kho của tôi"));
        }
        return chain;
    }

    private static bool IsDescendant(SqliteConnection conn, long folderId, long candidateId)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            WITH RECURSIVE tree(fid) AS (
                SELECT $root
                UNION ALL
                SELECT f.id FROM folders f JOIN tree t ON f.parent_id = t.fid
            )
            SELECT 1 FROM tree WHERE fid = $cand LIMIT 1;
            """;
        cmd.Parameters.AddWithValue("$root", folderId);
        cmd.Parameters.AddWithValue("$cand", candidateId);
        return cmd.ExecuteScalar() is not null;
    }

    private static string NormalizeColor(string? color)
    {
        var c = (color ?? string.Empty).Trim();
        if (c.Length == 7 && c[0] == '#')
            return c;
        return "#3b82f6";
    }

    private static MediaItem ReadMedia(SqliteDataReader r) => new(
        r.GetInt64(0),
        r.GetString(1),
        r.GetString(2),
        r.GetString(3),
        r.IsDBNull(4) ? null : r.GetString(4),
        r.GetString(5),
        r.GetString(6),
        r.GetInt64(7),
        r.IsDBNull(8) ? null : r.GetInt32(8),
        r.IsDBNull(9) ? null : r.GetInt32(9),
        r.GetString(10),
        r.GetString(11),
        r.IsDBNull(12) ? null : r.GetString(12),
        r.IsDBNull(13) ? null : r.GetString(13),
        !r.IsDBNull(14) && r.GetInt64(14) != 0,
        r.IsDBNull(15) ? null : r.GetString(15),
        r.IsDBNull(16) ? null : r.GetString(16));
}
