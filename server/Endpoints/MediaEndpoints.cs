using System.Diagnostics;
using Microsoft.Data.Sqlite;
using UpAnh.Server.Data;
using UpAnh.Server.Services;

namespace UpAnh.Server.Endpoints;

public sealed record FavoriteRequest(bool IsFavorite);
public sealed record BatchIdsRequest(List<long> Ids, bool Permanent = false);

public static class MediaEndpoints
{
    private const string MediaSelectColumns =
        "id, sha256, file_name, relative_path, thumb_path, mime_type, media_type, file_size, width, height, taken_at, uploaded_at, album_name, device_name, is_favorite, deleted_at, storage_root";

    private static MediaItem ReadMediaItem(SqliteDataReader r) => new(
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

    public static void MapMediaEndpoints(this WebApplication app)
    {
        app.MapGet("/api/media", (
            HttpContext ctx,
            StorageGuard storage,
            AuthService auth,
            UpAnhDb db,
            string? cursor,
            string? type,
            string? album,
            string? search,
            int? favorite,
            int? trash,
            int? limit) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var pageSize = Math.Clamp(limit ?? 60, 1, 120);
            var isTrash = trash == 1;

            using var conn = db.OpenConnection();
            using var cmd = conn.CreateCommand();

            var conditions = new List<string>
            {
                isTrash ? "deleted_at IS NOT NULL" : "deleted_at IS NULL"
            };

            if (!isTrash && favorite == 1)
            {
                conditions.Add("is_favorite = 1");
            }
            if (!string.IsNullOrWhiteSpace(type) && (type == "image" || type == "video" || type == "file"))
            {
                conditions.Add("media_type = $type");
                cmd.Parameters.AddWithValue("$type", type);
            }
            if (!string.IsNullOrWhiteSpace(album))
            {
                conditions.Add("album_name = $album");
                cmd.Parameters.AddWithValue("$album", album);
            }
            if (!string.IsNullOrWhiteSpace(search))
            {
                conditions.Add("(file_name LIKE $search OR album_name LIKE $search)");
                cmd.Parameters.AddWithValue("$search", $"%{search.Trim()}%");
            }

            var orderCol = isTrash ? "deleted_at" : "taken_at";
            if (!string.IsNullOrWhiteSpace(cursor))
            {
                var parts = cursor.Split('|', 2);
                if (parts.Length == 2 && long.TryParse(parts[1], out var cursorId))
                {
                    conditions.Add($"({orderCol} < $ctaken OR ({orderCol} = $ctaken AND id < $cid))");
                    cmd.Parameters.AddWithValue("$ctaken", parts[0]);
                    cmd.Parameters.AddWithValue("$cid", cursorId);
                }
            }

            var whereSql = $"WHERE {string.Join(" AND ", conditions)}";
            cmd.CommandText = $"""
                SELECT {MediaSelectColumns}
                FROM media_items
                {whereSql}
                ORDER BY {orderCol} DESC, id DESC
                LIMIT $limit;
                """;
            cmd.Parameters.AddWithValue("$limit", pageSize + 1);

            var items = new List<MediaItem>(pageSize + 1);
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                items.Add(ReadMediaItem(r));
            }

            string? nextCursor = null;
            if (items.Count > pageSize)
            {
                items.RemoveAt(items.Count - 1);
                var last = items[^1];
                var cursorDate = isTrash ? (last.DeletedAt ?? last.TakenAt) : last.TakenAt;
                nextCursor = $"{cursorDate}|{last.Id}";
            }

            return Results.Ok(new { items, nextCursor });
        });

        app.MapGet("/api/media/albums", (HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            using var conn = db.OpenConnection();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                SELECT COALESCE(NULLIF(album_name, ''), 'Khác') AS alb, COUNT(*) AS cnt
                FROM media_items
                WHERE deleted_at IS NULL
                GROUP BY alb
                ORDER BY cnt DESC, alb ASC;
                """;
            var albums = new List<AlbumCount>();
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                albums.Add(new AlbumCount(r.GetString(0), r.GetInt64(1)));
            }
            return Results.Ok(new { albums });
        });

        app.MapGet("/api/media/memories", (HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            using var conn = db.OpenConnection();
            var items = new List<MediaItem>();
            var kind = "on_this_day";
            var title = "Ngày này năm xưa";

            using (var cmd = conn.CreateCommand())
            {
                cmd.CommandText = $"""
                    SELECT {MediaSelectColumns}
                    FROM media_items
                    WHERE deleted_at IS NULL
                      AND media_type IN ('image', 'video')
                      AND strftime('%m-%d', taken_at) = strftime('%m-%d', 'now')
                      AND strftime('%Y', taken_at) < strftime('%Y', 'now')
                    ORDER BY taken_at DESC
                    LIMIT 15;
                    """;
                using var r = cmd.ExecuteReader();
                while (r.Read())
                    items.Add(ReadMediaItem(r));
            }

            if (items.Count == 0)
            {
                kind = "highlights";
                title = "Khoảnh khắc nổi bật";
                using var cmd = conn.CreateCommand();
                cmd.CommandText = $"""
                    SELECT {MediaSelectColumns}
                    FROM media_items
                    WHERE deleted_at IS NULL
                      AND media_type IN ('image', 'video')
                    ORDER BY is_favorite DESC, taken_at DESC, id DESC
                    LIMIT 12;
                    """;
                using var r = cmd.ExecuteReader();
                while (r.Read())
                    items.Add(ReadMediaItem(r));
            }

            return Results.Ok(new { kind, title, items });
        });

        app.MapGet("/api/media/{id:long}/thumb", (long id, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            string? thumbRel = null;
            string? storageRoot = null;
            using (var conn = db.OpenConnection())
            {
                using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT thumb_path, storage_root FROM media_items WHERE id = $id LIMIT 1;";
                cmd.Parameters.AddWithValue("$id", id);
                using var r = cmd.ExecuteReader();
                if (r.Read())
                {
                    thumbRel = r.IsDBNull(0) ? null : r.GetString(0);
                    storageRoot = r.IsDBNull(1) ? null : r.GetString(1);
                }
            }

            if (string.IsNullOrEmpty(thumbRel))
                return Results.NotFound();

            var fullPath = storage.ResolvePath(storageRoot, thumbRel);
            if (!File.Exists(fullPath))
                return Results.NotFound();

            var contentType = fullPath.EndsWith(".webp", StringComparison.OrdinalIgnoreCase)
                ? "image/webp"
                : "image/jpeg";

            ctx.Response.Headers.CacheControl = "public, max-age=31536000, immutable";
            return Results.File(fullPath, contentType);
        });

        app.MapGet("/api/media/{id:long}/file", (long id, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db, int? download) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            string? relPath;
            string? fileName;
            string? mimeType;
            string? storageRoot;
            string? sha256;

            using (var conn = db.OpenConnection())
            {
                using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT relative_path, file_name, mime_type, storage_root, sha256 FROM media_items WHERE id = $id LIMIT 1;";
                cmd.Parameters.AddWithValue("$id", id);
                using var r = cmd.ExecuteReader();
                if (!r.Read())
                    return Results.NotFound();

                relPath = r.GetString(0);
                fileName = r.GetString(1);
                mimeType = r.GetString(2);
                storageRoot = r.IsDBNull(3) ? null : r.GetString(3);
                sha256 = r.IsDBNull(4) ? null : r.GetString(4);
            }

            var fullPath = storage.ResolvePath(storageRoot, relPath);
            if (!File.Exists(fullPath))
                return Results.NotFound();

            if (download == 1)
                return Results.File(fullPath, mimeType, fileDownloadName: fileName, enableRangeProcessing: true);

            ctx.Response.Headers.CacheControl = "private, max-age=86400";
            var lastMod = new DateTimeOffset(File.GetLastWriteTimeUtc(fullPath), TimeSpan.Zero);
            var etag = !string.IsNullOrWhiteSpace(sha256)
                ? new Microsoft.Net.Http.Headers.EntityTagHeaderValue($"\"{sha256}\"")
                : null;
            return Results.File(
                fullPath,
                mimeType,
                lastModified: lastMod,
                entityTag: etag,
                enableRangeProcessing: true);
        });

        app.MapPost("/api/media/{id:long}/favorite", (long id, FavoriteRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            using var conn = db.OpenConnection();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "UPDATE media_items SET is_favorite = $fav WHERE id = $id;";
            cmd.Parameters.AddWithValue("$fav", req.IsFavorite ? 1 : 0);
            cmd.Parameters.AddWithValue("$id", id);
            var changed = cmd.ExecuteNonQuery();
            return changed > 0
                ? Results.Ok(new { id, isFavorite = req.IsFavorite })
                : Results.NotFound();
        });

        app.MapDelete("/api/media/{id:long}", (long id, int? permanent, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            if (permanent == 1)
            {
                var deleted = PermanentlyDeleteIds(db, storage, [id]);
                return deleted.Count > 0 ? Results.Ok(new { ok = true, permanent = true }) : Results.NotFound();
            }

            using var conn = db.OpenConnection();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "UPDATE media_items SET deleted_at = $now WHERE id = $id;";
            cmd.Parameters.AddWithValue("$now", DateTime.UtcNow.ToString("O"));
            cmd.Parameters.AddWithValue("$id", id);
            return cmd.ExecuteNonQuery() > 0
                ? Results.Ok(new { ok = true, permanent = false })
                : Results.NotFound();
        });

        app.MapPost("/api/media/batch-delete", (BatchIdsRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var ids = (req.Ids ?? []).Distinct().ToList();
            if (ids.Count == 0)
                return Results.Ok(new { count = 0, permanent = req.Permanent });

            if (req.Permanent)
            {
                var deleted = PermanentlyDeleteIds(db, storage, ids);
                return Results.Ok(new { count = deleted.Count, permanent = true });
            }

            var now = DateTime.UtcNow.ToString("O");
            int updated = 0;
            using (var conn = db.OpenConnection())
            {
                const int batchSize = 200;
                for (int i = 0; i < ids.Count; i += batchSize)
                {
                    var slice = ids.Skip(i).Take(batchSize).ToList();
                    using var cmd = conn.CreateCommand();
                    var paramNames = new List<string>(slice.Count);
                    for (int j = 0; j < slice.Count; j++)
                    {
                        var p = $"$id{j}";
                        paramNames.Add(p);
                        cmd.Parameters.AddWithValue(p, slice[j]);
                    }
                    cmd.Parameters.AddWithValue("$now", now);
                    cmd.CommandText = $"UPDATE media_items SET deleted_at = $now WHERE id IN ({string.Join(",", paramNames)});";
                    updated += cmd.ExecuteNonQuery();
                }
            }
            return Results.Ok(new { count = updated, permanent = false });
        });

        app.MapPost("/api/media/batch-restore", (BatchIdsRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var ids = (req.Ids ?? []).Distinct().ToList();
            if (ids.Count == 0)
                return Results.Ok(new { count = 0 });

            int restored = 0;
            using (var conn = db.OpenConnection())
            {
                const int batchSize = 200;
                for (int i = 0; i < ids.Count; i += batchSize)
                {
                    var slice = ids.Skip(i).Take(batchSize).ToList();
                    using var cmd = conn.CreateCommand();
                    var paramNames = new List<string>(slice.Count);
                    for (int j = 0; j < slice.Count; j++)
                    {
                        var p = $"$id{j}";
                        paramNames.Add(p);
                        cmd.Parameters.AddWithValue(p, slice[j]);
                    }
                    cmd.CommandText = $"UPDATE media_items SET deleted_at = NULL WHERE id IN ({string.Join(",", paramNames)});";
                    restored += cmd.ExecuteNonQuery();
                }
            }
            return Results.Ok(new { count = restored });
        });

        app.MapPost("/api/media/trash/empty", (HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var trashIds = new List<long>();
            using (var conn = db.OpenConnection())
            {
                using var sel = conn.CreateCommand();
                sel.CommandText = "SELECT id FROM media_items WHERE deleted_at IS NOT NULL;";
                using var r = sel.ExecuteReader();
                while (r.Read())
                    trashIds.Add(r.GetInt64(0));
            }

            if (trashIds.Count == 0)
                return Results.Ok(new { deletedCount = 0, freedBytes = 0L });

            var deleted = PermanentlyDeleteIds(db, storage, trashIds);
            var freedBytes = deleted.Sum(x => x.FileSize);
            return Results.Ok(new { deletedCount = deleted.Count, freedBytes });
        });

        app.MapGet("/api/stats", (HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing", storageOnline = false }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var drive = storage.GetDriveStats();
            long totalPhotos = 0;
            long totalVideos = 0;
            long totalFiles = 0;
            long totalBytes = 0;
            long favoriteCount = 0;
            long trashCount = 0;
            long trashBytes = 0;
            string? lastUploadedAt = null;

            using (var conn = db.OpenConnection())
            {
                using var cmd = conn.CreateCommand();
                cmd.CommandText = """
                    SELECT
                        COALESCE(SUM(CASE WHEN deleted_at IS NULL AND media_type = 'image' THEN 1 ELSE 0 END), 0),
                        COALESCE(SUM(CASE WHEN deleted_at IS NULL AND media_type = 'video' THEN 1 ELSE 0 END), 0),
                        COALESCE(SUM(CASE WHEN deleted_at IS NULL AND media_type = 'file' THEN 1 ELSE 0 END), 0),
                        COALESCE(SUM(CASE WHEN deleted_at IS NULL THEN file_size ELSE 0 END), 0),
                        MAX(CASE WHEN deleted_at IS NULL THEN uploaded_at ELSE NULL END),
                        COALESCE(SUM(CASE WHEN deleted_at IS NULL AND is_favorite = 1 THEN 1 ELSE 0 END), 0),
                        COALESCE(SUM(CASE WHEN deleted_at IS NOT NULL THEN 1 ELSE 0 END), 0),
                        COALESCE(SUM(CASE WHEN deleted_at IS NOT NULL THEN file_size ELSE 0 END), 0)
                    FROM media_items;
                    """;
                using var r = cmd.ExecuteReader();
                if (r.Read())
                {
                    totalPhotos = r.GetInt64(0);
                    totalVideos = r.GetInt64(1);
                    totalFiles = r.GetInt64(2);
                    totalBytes = r.GetInt64(3);
                    lastUploadedAt = r.IsDBNull(4) ? null : r.GetString(4);
                    favoriteCount = r.GetInt64(5);
                    trashCount = r.GetInt64(6);
                    trashBytes = r.GetInt64(7);
                }
            }

            var proc = Process.GetCurrentProcess();
            var poolDrives = storage.GetPoolStatuses();
            return Results.Ok(new
            {
                storageOnline = true,
                vaultPath = storage.VaultPath,
                vaultPaths = storage.VaultPaths,
                minFreeSpaceGb = storage.MinFreeSpaceGb,
                poolDrives,
                driveTotalBytes = drive?.TotalBytes ?? 0,
                driveFreeBytes = drive?.FreeBytes ?? 0,
                totalPhotos,
                totalVideos,
                totalFiles,
                totalBytes,
                favoriteCount,
                trashCount,
                trashBytes,
                lastUploadedAt,
                workingSetBytes = proc.WorkingSet64
            });
        });
    }

    private static List<(long Id, long FileSize)> PermanentlyDeleteIds(UpAnhDb db, StorageGuard storage, List<long> ids)
    {
        var targets = new List<(long Id, string RelPath, string? ThumbRel, long FileSize, string? StorageRoot)>();

        using (var conn = db.OpenConnection())
        {
            const int batchSize = 200;
            for (int i = 0; i < ids.Count; i += batchSize)
            {
                var slice = ids.Skip(i).Take(batchSize).ToList();
                using (var sel = conn.CreateCommand())
                {
                    var paramNames = new List<string>(slice.Count);
                    for (int j = 0; j < slice.Count; j++)
                    {
                        var p = $"$id{j}";
                        paramNames.Add(p);
                        sel.Parameters.AddWithValue(p, slice[j]);
                    }
                    sel.CommandText = $"SELECT id, relative_path, thumb_path, file_size, storage_root FROM media_items WHERE id IN ({string.Join(",", paramNames)});";
                    using var r = sel.ExecuteReader();
                    while (r.Read())
                    {
                        targets.Add((
                            r.GetInt64(0),
                            r.GetString(1),
                            r.IsDBNull(2) ? null : r.GetString(2),
                            r.GetInt64(3),
                            r.IsDBNull(4) ? null : r.GetString(4)));
                    }
                }

                using (var del = conn.CreateCommand())
                {
                    var paramNames = new List<string>(slice.Count);
                    for (int j = 0; j < slice.Count; j++)
                    {
                        var p = $"$id{j}";
                        paramNames.Add(p);
                        del.Parameters.AddWithValue(p, slice[j]);
                    }
                    del.CommandText = $"DELETE FROM media_items WHERE id IN ({string.Join(",", paramNames)});";
                    del.ExecuteNonQuery();
                }

                using (var delShares = conn.CreateCommand())
                {
                    var paramNames = new List<string>(slice.Count);
                    for (int j = 0; j < slice.Count; j++)
                    {
                        var p = $"$id{j}";
                        paramNames.Add(p);
                        delShares.Parameters.AddWithValue(p, slice[j]);
                    }
                    delShares.CommandText = $"DELETE FROM shares WHERE target_type = 'media' AND target_id IN ({string.Join(",", paramNames)});";
                    delShares.ExecuteNonQuery();
                }
            }
        }

        foreach (var t in targets)
        {
            try
            {
                if (!string.IsNullOrEmpty(t.RelPath))
                {
                    var origFull = storage.ResolvePath(t.StorageRoot, t.RelPath);
                    if (File.Exists(origFull)) File.Delete(origFull);
                }
                if (!string.IsNullOrEmpty(t.ThumbRel))
                {
                    var thumbFull = storage.ResolvePath(t.StorageRoot, t.ThumbRel);
                    if (File.Exists(thumbFull)) File.Delete(thumbFull);
                }
            }
            catch
            {
                // Best effort disk cleanup
            }
        }

        return targets.Select(t => (t.Id, t.FileSize)).ToList();
    }
}
