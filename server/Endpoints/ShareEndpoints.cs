using QRCoder;
using UpAnh.Server.Data;
using UpAnh.Server.Services;

namespace UpAnh.Server.Endpoints;

public sealed record CreateShareRequest(
    string TargetType,
    long? TargetId = null,
    List<long>? MediaIds = null,
    string? Title = null,
    string? Description = null,
    string? Password = null,
    double? ExpiresInHours = null,
    bool AllowDownload = true
);

public sealed record UpdateShareRequest(
    string? Title = null,
    string? Description = null,
    string? Password = null,
    bool ClearPassword = false,
    bool? AllowDownload = null,
    bool? IsActive = null,
    double? ExpiresInHours = null,
    bool ClearExpiry = false
);

public sealed record UnlockShareRequest(string Password);
public sealed record OwnerDownloadZipRequest(List<long>? MediaIds = null, long? FolderId = null, string? Name = null);
public sealed record UpdateTunnelConfigRequest(string? CustomPublicUrl = null, bool? ShareOnly = null);

public static class ShareEndpoints
{
    public static void MapShareEndpoints(this WebApplication app)
    {
        // ========== Authenticated Share Management ==========
        app.MapGet("/api/shares", (HttpContext ctx, StorageGuard storage, AuthService auth, ShareService shares, PublicTunnelService tunnel) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            return Results.Ok(new
            {
                shares = shares.ListShares(),
                publicBaseUrl = tunnel.GetPublicBaseUrl()
            });
        });

        app.MapPost("/api/shares", (CreateShareRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, ShareService shares, PublicTunnelService tunnel) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            try
            {
                var created = shares.CreateShare(
                    req.TargetType,
                    req.TargetId,
                    req.MediaIds,
                    req.Title,
                    req.Description,
                    req.Password,
                    req.ExpiresInHours,
                    req.AllowDownload);
                return Results.Ok(new
                {
                    share = created,
                    sharePath = $"/s/{created.Token}",
                    publicBaseUrl = tunnel.GetPublicBaseUrl()
                });
            }
            catch (ArgumentException ex)
            {
                return Results.BadRequest(new { error = ex.Message });
            }
        });

        app.MapPatch("/api/shares/{id:long}", (long id, UpdateShareRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, ShareService shares) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var updated = shares.UpdateShare(
                id,
                req.Title,
                req.Description,
                req.Password,
                req.ClearPassword,
                req.AllowDownload,
                req.IsActive,
                req.ExpiresInHours,
                req.ClearExpiry);

            return updated is null
                ? Results.NotFound(new { error = "Liên kết chia sẻ không tồn tại." })
                : Results.Ok(new { share = updated });
        });

        app.MapDelete("/api/shares/{id:long}", (long id, HttpContext ctx, StorageGuard storage, AuthService auth, ShareService shares) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            return shares.DeleteShare(id) ? Results.Ok(new { ok = true }) : Results.NotFound();
        });

        app.MapGet("/api/shares/{id:long}/qr", (long id, string? url, HttpContext ctx, StorageGuard storage, AuthService auth, ShareService shares) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var share = shares.GetShareById(id);
            if (share is null)
                return Results.NotFound();

            var targetUrl = !string.IsNullOrWhiteSpace(url)
                ? url.Trim()
                : $"{ctx.Request.Scheme}://{ctx.Request.Host}/s/{share.Token}";

            using var qrGenerator = new QRCodeGenerator();
            using var qrData = qrGenerator.CreateQrCode(targetUrl, QRCodeGenerator.ECCLevel.M);
            var qrCode = new PngByteQRCode(qrData);
            var pngBytes = qrCode.GetGraphic(8);
            var dataUri = $"data:image/png;base64,{Convert.ToBase64String(pngBytes)}";

            return Results.Ok(new { qrDataUri = dataUri, url = targetUrl });
        });

        app.MapPost("/api/media/download-zip", (OwnerDownloadZipRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UpAnhDb db, ShareService shares) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            using var conn = db.OpenConnection();
            var entries = shares.CollectFilesForOwnerZip(conn, req.MediaIds, req.FolderId);
            var title = !string.IsNullOrWhiteSpace(req.Name)
                ? req.Name!
                : (req.FolderId is long fid ? FolderEndpoints.GetFolderSummary(conn, fid)?.Name ?? "folder" : "upanh-files");
            return ShareService.BuildTempZipResult(entries, title);
        });

        // ========== Public Tunnel Controls (Web + Mobile) ==========
        app.MapGet("/api/tunnel/status", (HttpContext ctx, AuthService auth, PublicTunnelService tunnel) =>
        {
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            return Results.Ok(tunnel.GetStatus());
        });

        app.MapPost("/api/tunnel/start", async (HttpContext ctx, AuthService auth, PublicTunnelService tunnel, CancellationToken ct) =>
        {
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var localPort = ctx.Connection.LocalPort > 0
                ? ctx.Connection.LocalPort
                : (ctx.Request.Host.Port ?? 9800);
            var status = await tunnel.StartQuickTunnelAsync(localPort, ct);
            if (!status.Running)
            {
                return Results.Json(new
                {
                    error = status.LastError ?? "Không khởi động được Public Tunnel.",
                    status
                }, statusCode: 500);
            }
            return Results.Ok(status);
        });

        app.MapPost("/api/tunnel/stop", (HttpContext ctx, AuthService auth, PublicTunnelService tunnel) =>
        {
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            return Results.Ok(tunnel.StopQuickTunnel());
        });

        app.MapPost("/api/tunnel/config", (UpdateTunnelConfigRequest req, HttpContext ctx, AuthService auth, PublicTunnelService tunnel) =>
        {
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            try
            {
                return Results.Ok(tunnel.UpdateConfig(req.CustomPublicUrl, req.ShareOnly));
            }
            catch (ArgumentException ex)
            {
                return Results.BadRequest(new { error = ex.Message });
            }
        });

        // ========== Public Share Viewer & Endpoints ==========
        app.MapGet("/s/{token}", (string token, IWebHostEnvironment env) =>
        {
            var htmlPath = Path.Combine(env.WebRootPath, "share.html");
            if (!File.Exists(htmlPath))
                return Results.NotFound("Share UI missing.");

            return Results.File(htmlPath, "text/html; charset=utf-8");
        });

        app.MapGet("/api/public/shares/{token}", (
            string token,
            long? folderId,
            HttpContext ctx,
            StorageGuard storage,
            UpAnhDb db,
            ShareService shares) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Ổ cứng lưu trữ hiện đang offline." }, statusCode: 503);

            var share = shares.GetShareByToken(token);
            if (share is null || ShareService.IsExpiredOrInactive(share))
                return Results.NotFound(new { error = "Liên kết chia sẻ không tồn tại hoặc đã hết hạn." });

            if (!shares.IsUnlocked(ctx, share))
            {
                return Results.Ok(new
                {
                    status = "locked",
                    title = share.Title,
                    description = share.Description,
                    targetType = share.TargetType,
                    expiresAt = share.ExpiresAt,
                    allowDownload = share.AllowDownload
                });
            }

            if (folderId is null)
            {
                shares.IncrementView(share.Id);
            }

            using var conn = db.OpenConnection();
            var shareInfo = new
            {
                token = share.Token,
                targetType = share.TargetType,
                title = share.Title,
                description = share.Description,
                allowDownload = share.AllowDownload,
                expiresAt = share.ExpiresAt,
                viewCount = share.ViewCount + (folderId is null ? 1 : 0),
                downloadCount = share.DownloadCount,
                createdAt = share.CreatedAt
            };

            if (share.TargetType == "media" && share.TargetId is long mediaId)
            {
                var item = ReadSinglePublicMedia(conn, mediaId);
                if (item is null)
                    return Results.NotFound(new { error = "Tệp được chia sẻ không còn tồn tại." });

                return Results.Ok(new
                {
                    status = "ok",
                    share = shareInfo,
                    breadcrumbs = Array.Empty<BreadcrumbItem>(),
                    folders = Array.Empty<FolderInfo>(),
                    items = new[] { item }
                });
            }

            if (share.TargetType == "collection")
            {
                var items = ReadCollectionMedia(conn, share.Id);
                return Results.Ok(new
                {
                    status = "ok",
                    share = shareInfo,
                    breadcrumbs = Array.Empty<BreadcrumbItem>(),
                    folders = Array.Empty<FolderInfo>(),
                    items
                });
            }

            if (share.TargetType == "folder" && share.TargetId is long rootFolderId)
            {
                var targetFolderId = folderId ?? rootFolderId;
                if (!shares.IsSubfolderInShare(conn, rootFolderId, targetFolderId))
                    return Results.NotFound(new { error = "Thư mục không thuộc liên kết chia sẻ này." });

                var currentFolder = FolderEndpoints.GetFolderSummary(conn, targetFolderId);
                if (currentFolder is null)
                    return Results.NotFound(new { error = "Thư mục được chia sẻ không còn tồn tại." });

                var breadcrumbs = FolderEndpoints.BuildBreadcrumbs(conn, targetFolderId, rootStopId: rootFolderId);
                var subFolders = FolderEndpoints.ListChildFolders(conn, targetFolderId)
                    .Select(f => f with { ActiveShareToken = null })
                    .ToList();
                var items = FolderEndpoints.ListFolderMedia(conn, targetFolderId);

                return Results.Ok(new
                {
                    status = "ok",
                    share = shareInfo,
                    currentFolderId = targetFolderId,
                    rootFolderId,
                    breadcrumbs,
                    folders = subFolders,
                    items
                });
            }

            return Results.NotFound(new { error = "Liên kết chia sẻ không hợp lệ." });
        });

        app.MapPost("/api/public/shares/{token}/unlock", (
            string token,
            UnlockShareRequest req,
            HttpContext ctx,
            StorageGuard storage,
            ShareService shares) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Ổ cứng lưu trữ hiện đang offline." }, statusCode: 503);

            var share = shares.GetShareByToken(token);
            if (share is null || ShareService.IsExpiredOrInactive(share))
                return Results.NotFound(new { error = "Liên kết chia sẻ không tồn tại hoặc đã hết hạn." });

            if (!share.HasPassword)
                return Results.Ok(new { ok = true });

            if (string.IsNullOrEmpty(req.Password) || !AuthService.VerifySecret(req.Password, share.PasswordHash!))
                return Results.Json(new { error = "Mật khẩu không đúng." }, statusCode: 401);

            shares.SetUnlockCookie(ctx, share.Token);
            return Results.Ok(new { ok = true });
        });

        app.MapGet("/api/public/shares/{token}/media/{mediaId:long}/thumb", (
            string token,
            long mediaId,
            HttpContext ctx,
            StorageGuard storage,
            UpAnhDb db,
            ShareService shares) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline" }, statusCode: 503);

            var share = shares.GetShareByToken(token);
            if (share is null || ShareService.IsExpiredOrInactive(share))
                return Results.NotFound();
            if (!shares.IsUnlocked(ctx, share))
                return Results.Unauthorized();

            string? thumbRel = null;
            string? storageRoot = null;
            using (var conn = db.OpenConnection())
            {
                if (!shares.IsMediaAllowedInShare(conn, share, mediaId))
                    return Results.NotFound();

                using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT thumb_path, storage_root FROM media_items WHERE id = $id AND deleted_at IS NULL LIMIT 1;";
                cmd.Parameters.AddWithValue("$id", mediaId);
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
            ctx.Response.Headers.CacheControl = "private, max-age=3600";
            return Results.File(fullPath, contentType);
        });

        app.MapGet("/api/public/shares/{token}/media/{mediaId:long}/file", (
            string token,
            long mediaId,
            int? download,
            HttpContext ctx,
            StorageGuard storage,
            UpAnhDb db,
            ShareService shares) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline" }, statusCode: 503);

            var share = shares.GetShareByToken(token);
            if (share is null || ShareService.IsExpiredOrInactive(share))
                return Results.NotFound();
            if (!shares.IsUnlocked(ctx, share))
                return Results.Unauthorized();

            if (download == 1 && !share.AllowDownload)
                return Results.Json(new { error = "Chủ sở hữu đã tắt tính năng tải xuống." }, statusCode: 403);

            string relPath;
            string fileName;
            string mimeType;
            string? storageRoot;
            string? sha256;

            using (var conn = db.OpenConnection())
            {
                if (!shares.IsMediaAllowedInShare(conn, share, mediaId))
                    return Results.NotFound();

                using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT relative_path, file_name, mime_type, storage_root, sha256 FROM media_items WHERE id = $id AND deleted_at IS NULL LIMIT 1;";
                cmd.Parameters.AddWithValue("$id", mediaId);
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
            {
                shares.IncrementDownload(share.Id);
                return Results.File(fullPath, mimeType, fileDownloadName: fileName, enableRangeProcessing: true);
            }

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

        app.MapGet("/api/public/shares/{token}/zip", (
            string token,
            long? folderId,
            HttpContext ctx,
            StorageGuard storage,
            UpAnhDb db,
            ShareService shares) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline" }, statusCode: 503);

            var share = shares.GetShareByToken(token);
            if (share is null || ShareService.IsExpiredOrInactive(share))
                return Results.NotFound(new { error = "Liên kết chia sẻ không tồn tại hoặc đã hết hạn." });
            if (!shares.IsUnlocked(ctx, share))
                return Results.Unauthorized();
            if (!share.AllowDownload)
                return Results.Json(new { error = "Chủ sở hữu đã tắt tính năng tải xuống." }, statusCode: 403);

            using var conn = db.OpenConnection();
            var zipName = share.Title;
            if (folderId is long subId)
            {
                if (share.TargetType != "folder" || share.TargetId is not long rootId || !shares.IsSubfolderInShare(conn, rootId, subId))
                    return Results.NotFound(new { error = "Thư mục không hợp lệ." });
                zipName = FolderEndpoints.GetFolderSummary(conn, subId)?.Name ?? share.Title;
            }

            var entries = shares.CollectFilesForShare(conn, share, folderId);
            if (entries.Count == 0)
                return Results.NotFound(new { error = "Không có tệp nào để tải." });

            shares.IncrementDownload(share.Id);
            return ShareService.BuildTempZipResult(entries, zipName);
        });
    }

    private static MediaItem? ReadSinglePublicMedia(Microsoft.Data.Sqlite.SqliteConnection conn, long mediaId)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT id, sha256, file_name, relative_path, thumb_path, mime_type, media_type, file_size, width, height, taken_at, uploaded_at, album_name, device_name, is_favorite, deleted_at, storage_root
            FROM media_items
            WHERE id = $id AND deleted_at IS NULL
            LIMIT 1;
            """;
        cmd.Parameters.AddWithValue("$id", mediaId);
        using var r = cmd.ExecuteReader();
        if (!r.Read())
            return null;

        return new MediaItem(
            r.GetInt64(0), r.GetString(1), r.GetString(2), r.GetString(3),
            r.IsDBNull(4) ? null : r.GetString(4), r.GetString(5), r.GetString(6),
            r.GetInt64(7), r.IsDBNull(8) ? null : r.GetInt32(8), r.IsDBNull(9) ? null : r.GetInt32(9),
            r.GetString(10), r.GetString(11), r.IsDBNull(12) ? null : r.GetString(12),
            r.IsDBNull(13) ? null : r.GetString(13), !r.IsDBNull(14) && r.GetInt64(14) != 0,
            r.IsDBNull(15) ? null : r.GetString(15), r.IsDBNull(16) ? null : r.GetString(16));
    }

    private static List<MediaItem> ReadCollectionMedia(Microsoft.Data.Sqlite.SqliteConnection conn, long shareId)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT m.id, m.sha256, m.file_name, m.relative_path, m.thumb_path, m.mime_type, m.media_type, m.file_size, m.width, m.height, m.taken_at, m.uploaded_at, m.album_name, m.device_name, m.is_favorite, m.deleted_at, m.storage_root
            FROM share_items si
            JOIN media_items m ON m.id = si.media_id
            WHERE si.share_id = $sid AND m.deleted_at IS NULL
            ORDER BY m.taken_at DESC, m.id DESC;
            """;
        cmd.Parameters.AddWithValue("$sid", shareId);
        var list = new List<MediaItem>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            list.Add(new MediaItem(
                r.GetInt64(0), r.GetString(1), r.GetString(2), r.GetString(3),
                r.IsDBNull(4) ? null : r.GetString(4), r.GetString(5), r.GetString(6),
                r.GetInt64(7), r.IsDBNull(8) ? null : r.GetInt32(8), r.IsDBNull(9) ? null : r.GetInt32(9),
                r.GetString(10), r.GetString(11), r.IsDBNull(12) ? null : r.GetString(12),
                r.IsDBNull(13) ? null : r.GetString(13), !r.IsDBNull(14) && r.GetInt64(14) != 0,
                r.IsDBNull(15) ? null : r.GetString(15), r.IsDBNull(16) ? null : r.GetString(16)));
        }
        return list;
    }
}
